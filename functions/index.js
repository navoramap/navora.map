const { initializeApp } = require('firebase-admin/app');
const { createHash, timingSafeEqual } = require('node:crypto');
const { getAuth } = require('firebase-admin/auth');
const {
  FieldPath,
  FieldValue,
  getFirestore,
} = require('firebase-admin/firestore');
const { getStorage } = require('firebase-admin/storage');
const { logger } = require('firebase-functions');
const { defineSecret } = require('firebase-functions/params');
const { HttpsError, onCall } = require('firebase-functions/v2/https');
const { onDocumentCreated } = require('firebase-functions/v2/firestore');
const { onSchedule } = require('firebase-functions/v2/scheduler');
const { setGlobalOptions } = require('firebase-functions/v2');
const { hasRecentAuthentication } = require('./account_deletion_policy');
const { deleteExpiredUserHistory } = require('./history_retention');
const { deleteAllPublicChatMessages } = require('./public_chat_moderation');
const {
  getDailyQuota,
  getDailyQuotaDate,
  getQuotaReservationSource,
} = require('./daily_quota_policy');
const { getRetentionCutoffs } = require('./retention_policy');
const {
  getRoomJoinFailureState,
  isValidRoomPasswordHash,
} = require('./room_join_policy');
const {
  CHAT_ADMIN_ACTION_RETENTION_MS,
  CHAT_MESSAGE_MIN_INTERVAL_MS,
  CHAT_USER_MUTE_MS,
  checkChatMessagePolicy,
} = require('./chat_moderation_policy');
const { buildGoogleMapsRequest } = require('./google_maps_proxy');

const storageBucket = process.env.FIREBASE_STORAGE_BUCKET
  || 'navoramapa.firebasestorage.app';
const googleMapsServerApiKey = defineSecret('GOOGLE_MAPS_SERVER_API_KEY');

initializeApp({ storageBucket });
setGlobalOptions({
  region: 'europe-west1',
  maxInstances: 10,
  invoker: 'public',
});

const PAGE_SIZE = 100;
const QUOTA_RESERVATION_LIFETIME_MS = 10 * 60 * 1000;
const PUBLIC_CALLABLE_OPTIONS = { invoker: 'public' };

function requireUser(request) {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Oturum açmanız gerekiyor.');
  }
  return request.auth.uid;
}

function requireChatAdmin(request) {
  const uid = requireUser(request);
  if (request.auth.token.admin !== true) {
    throw new HttpsError(
        'permission-denied',
        'Bu işlem için yönetici yetkisi gerekiyor.',
    );
  }
  return uid;
}

function moderationEventReference(db, messageReference) {
  const eventId = createHash('sha256')
      .update(messageReference.path)
      .digest('hex');
  return db.collection('chat_message_moderation_events').doc(eventId);
}

function validateChatText(value) {
  if (typeof value !== 'string') return null;
  const text = value.trim();
  return text.length > 0 && text.length <= 2000 ? text : null;
}

exports.sendChatMessage = onCall(PUBLIC_CALLABLE_OPTIONS, async (request) => {
  const uid = requireUser(request);
  const { messageType, roomId, senderName } = request.data ?? {};
  const text = validateChatText(request.data?.text);
  if (
    (messageType !== 'public' && messageType !== 'room') ||
    text === null ||
    typeof senderName !== 'string' ||
    senderName.trim().length === 0 ||
    senderName.trim().length > 120
  ) {
    throw new HttpsError('invalid-argument', 'Geçersiz sohbet mesajı.');
  }

  const latitude = request.data?.latitude;
  const longitude = request.data?.longitude;
  if (
    (latitude != null &&
      (typeof latitude !== 'number' || latitude < -90 || latitude > 90)) ||
    (longitude != null &&
      (typeof longitude !== 'number' || longitude < -180 || longitude > 180))
  ) {
    throw new HttpsError('invalid-argument', 'Geçersiz konum bilgisi.');
  }
  if (
    messageType === 'room' &&
    (typeof roomId !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(roomId))
  ) {
    throw new HttpsError('invalid-argument', 'Geçersiz sohbet odası.');
  }

  const db = getFirestore();
  const messageReference = messageType === 'public'
    ? db.collection('public_chat_messages').doc()
    : db.collection('chat_rooms').doc(roomId).collection('messages').doc();
  const moderationEvent = moderationEventReference(db, messageReference);
  const rateReference = db.collection('chat_message_rate_limits').doc(uid);
  const userModerationReference = db
      .collection('chat_user_moderation')
      .doc(uid);
  const roomReference = messageType === 'room'
    ? db.collection('chat_rooms').doc(roomId)
    : null;
  const memberReference = roomReference
    ? roomReference.collection('members').doc(uid)
    : null;
  const now = new Date();

  await db.runTransaction(async (transaction) => {
    const [rateSnapshot, moderationSnapshot, roomSnapshot, memberSnapshot] =
      await Promise.all([
        transaction.get(rateReference),
        transaction.get(userModerationReference),
        roomReference ? transaction.get(roomReference) : Promise.resolve(null),
        memberReference ? transaction.get(memberReference) : Promise.resolve(null),
      ]);

    if (roomReference) {
      const room = roomSnapshot.data();
      const isSchemaV2Member = memberSnapshot.exists;
      const isLegacyMember = Array.isArray(room?.member_ids) &&
        room.member_ids.includes(uid);
      if (!roomSnapshot.exists || (!isSchemaV2Member && !isLegacyMember)) {
        throw new HttpsError(
            'permission-denied',
            'Bu sohbet odasına mesaj gönderme yetkin yok.',
        );
      }
    }

    const policy = checkChatMessagePolicy({
      now,
      rateState: rateSnapshot.data() ?? {},
      moderationState: moderationSnapshot.data() ?? {},
    });
    if (!policy.allowed) {
      if (policy.reason === 'muted') {
        throw new HttpsError(
            'permission-denied',
            'Sohbet yazma yetkin 1 saatliğine kısıtlandı.',
        );
      }
      if (policy.reason === 'too-fast') {
        throw new HttpsError(
            'resource-exhausted',
            `Yeni mesaj göndermeden önce ${Math.ceil(CHAT_MESSAGE_MIN_INTERVAL_MS / 1000)} saniye bekle.`,
        );
      }
      throw new HttpsError(
          'resource-exhausted',
          'Dakikadaki mesaj sınırına ulaştın. Biraz sonra tekrar dene.',
      );
    }

    const timestamp = FieldValue.serverTimestamp();
    const messageData = messageType === 'public'
      ? {
        senderId: uid,
        senderName: senderName.trim(),
        text,
        ...(latitude != null ? { latitude } : {}),
        ...(longitude != null ? { longitude } : {}),
        createdAt: timestamp,
      }
      : {
        sender: senderName.trim(),
        sender_id: uid,
        text,
        time: 'Şimdi',
        created_at: timestamp,
      };

    transaction.create(messageReference, messageData);
    transaction.set(rateReference, {
      last_message_at: timestamp,
      message_count: policy.nextRateState.message_count,
      window_started_at: policy.nextRateState.window_started_at,
      updated_at: timestamp,
    });
    transaction.create(moderationEvent, {
      expires_at: new Date(now.getTime() + 7 * 24 * 60 * 60 * 1000),
      created_at: timestamp,
    });
  });

  return { messageId: messageReference.id };
});

async function moderateCreatedChatMessage(event) {
  const messageSnapshot = event.data;
  if (!messageSnapshot) return;
  const message = messageSnapshot.data();
  const uid = message.senderId ?? message.sender_id;
  if (typeof uid !== 'string' || uid.length === 0) {
    await messageSnapshot.ref.delete();
    return;
  }

  const db = getFirestore();
  const eventReference = moderationEventReference(db, messageSnapshot.ref);
  const rateReference = db.collection('chat_message_rate_limits').doc(uid);
  const userModerationReference = db
      .collection('chat_user_moderation')
      .doc(uid);
  const now = new Date();

  await db.runTransaction(async (transaction) => {
    const [eventState, rateState, moderationState] = await Promise.all([
      transaction.get(eventReference),
      transaction.get(rateReference),
      transaction.get(userModerationReference),
    ]);
    if (eventState.exists) return;

    const policy = checkChatMessagePolicy({
      now,
      rateState: rateState.data() ?? {},
      moderationState: moderationState.data() ?? {},
    });
    transaction.create(eventReference, {
      expires_at: new Date(now.getTime() + 7 * 24 * 60 * 60 * 1000),
      created_at: FieldValue.serverTimestamp(),
    });
    if (!policy.allowed) {
      transaction.delete(messageSnapshot.ref);
      return;
    }

    transaction.set(rateReference, {
      last_message_at: now,
      message_count: policy.nextRateState.message_count,
      window_started_at: policy.nextRateState.window_started_at,
      updated_at: FieldValue.serverTimestamp(),
    });
  });
}

exports.moderatePublicChatMessage = onDocumentCreated(
    'public_chat_messages/{messageId}',
    moderateCreatedChatMessage,
);

exports.moderateRoomChatMessage = onDocumentCreated(
    'chat_rooms/{roomId}/messages/{messageId}',
    moderateCreatedChatMessage,
);

exports.reviewChatMessageReport = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
      const adminUid = requireChatAdmin(request);
      const { reportId, action } = request.data ?? {};
      if (
        typeof reportId !== 'string' ||
        !/^[A-Za-z0-9_-]{1,128}$/.test(reportId) ||
        !['dismiss', 'delete', 'mute'].includes(action)
      ) {
        throw new HttpsError('invalid-argument', 'Geçersiz moderasyon işlemi.');
      }

      const db = getFirestore();
      const reportReference = db.collection('chat_message_reports').doc(reportId);
      const logReference = db.collection('chat_admin_actions').doc();
      const now = new Date();
      await db.runTransaction(async (transaction) => {
        const reportSnapshot = await transaction.get(reportReference);
        if (!reportSnapshot.exists || reportSnapshot.data().status !== 'open') {
          throw new HttpsError(
              'failed-precondition',
              'Şikayet artık açık değil.',
          );
        }

        const report = reportSnapshot.data();
        const targetUid = report.sender_id;
        if (typeof targetUid !== 'string' || targetUid.length === 0) {
          throw new HttpsError(
              'failed-precondition',
              'Şikayette geçerli kullanıcı bilgisi bulunamadı.',
          );
        }

        if (action === 'delete') {
          const messageReference = report.message_type === 'public'
            ? db.collection('public_chat_messages').doc(report.message_id)
            : report.message_type === 'listing'
              ? db.collection('listing_conversations')
                  .doc(report.room_id)
                  .collection('messages')
                  .doc(report.message_id)
              : db.collection('chat_rooms')
                .doc(report.room_id)
                .collection('messages')
                .doc(report.message_id);
          transaction.delete(messageReference);
        } else if (action === 'mute') {
          transaction.set(
              db.collection('chat_user_moderation').doc(targetUid),
              {
                muted_until: new Date(now.getTime() + CHAT_USER_MUTE_MS),
                muted_by: adminUid,
                updated_at: FieldValue.serverTimestamp(),
              },
          );
        }

        transaction.update(reportReference, {
          status: action === 'dismiss' ? 'dismissed' : 'resolved',
          reviewed_by: adminUid,
          reviewed_at: FieldValue.serverTimestamp(),
        });
        transaction.create(logReference, {
          actor_uid: adminUid,
          action: action === 'mute'
            ? 'user_muted_1_hour'
            : action === 'delete'
              ? 'message_deleted'
              : 'report_dismissed',
          target_uid: targetUid,
          report_id: reportId,
          message_type: report.message_type ?? 'room',
          room_id: report.room_id,
          message_id: report.message_id,
          created_at: FieldValue.serverTimestamp(),
          expires_at: new Date(
              now.getTime() + CHAT_ADMIN_ACTION_RETENTION_MS,
          ),
        });
      });

      return { completed: true };
    },
);

exports.reviewContentReport = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
      const adminUid = requireChatAdmin(request);
      const { reportId, action } = request.data ?? {};
      if (
        typeof reportId !== 'string' ||
        !/^[A-Za-z0-9_-]{1,128}$/.test(reportId) ||
        !['dismiss', 'delete'].includes(action)
      ) {
        throw new HttpsError('invalid-argument', 'Geçersiz şikayet işlemi.');
      }

      const db = getFirestore();
      const reportReference = db.collection('content_reports').doc(reportId);
      const logReference = db.collection('chat_admin_actions').doc();
      let targetReference;
      let storagePrefix;

      await db.runTransaction(async (transaction) => {
        const reportSnapshot = await transaction.get(reportReference);
        if (!reportSnapshot.exists || reportSnapshot.data().status !== 'open') {
          throw new HttpsError(
              'failed-precondition',
              'Şikayet artık açık değil.',
          );
        }

        const report = reportSnapshot.data();
        const collectionByType = {
          property_listing: 'property_listings',
          lost_pet: 'lost_pet_reports',
          community_place: 'community_places',
          community_place_review: 'community_places',
        };
        const collectionName = collectionByType[report.content_type];
        const isReviewReport = report.content_type === 'community_place_review';
        if (
          !collectionName ||
          typeof report.content_id !== 'string' ||
          !/^[A-Za-z0-9_-]{1,128}$/.test(report.content_id) ||
          typeof report.content_owner_uid !== 'string' ||
          report.content_owner_uid.length === 0 ||
          (isReviewReport &&
            (typeof report.parent_content_id !== 'string' ||
              !/^[A-Za-z0-9_-]{1,128}$/.test(report.parent_content_id) ||
              !Number.isInteger(report.content_rating) ||
              report.content_rating < 1 ||
              report.content_rating > 5))
        ) {
          throw new HttpsError(
              'failed-precondition',
              'Şikayette geçerli içerik bilgisi bulunamadı.',
          );
        }

        const parentReference = isReviewReport
          ? db.collection('community_places').doc(report.parent_content_id)
          : null;
        targetReference = isReviewReport
          ? parentReference.collection('reviews').doc(report.content_id)
          : db.collection(collectionName).doc(report.content_id);
        const targetSnapshot = await transaction.get(targetReference);
        const parentSnapshot = parentReference
          ? await transaction.get(parentReference)
          : null;
        const targetData = targetSnapshot.data();
        if (
          !targetSnapshot.exists ||
          (isReviewReport
            ? !parentSnapshot.exists ||
              targetData.uid !== report.content_owner_uid ||
              (action === 'delete' &&
                (parentSnapshot.data().name !== report.content_title ||
                  targetData.rating !== report.content_rating ||
                  targetData.comment !== report.content_description))
            : targetData.owner_uid !== report.content_owner_uid)
        ) {
          throw new HttpsError(
              'not-found',
              'Şikayet edilen içerik artık bulunamıyor.',
          );
        }

        storagePrefix = isReviewReport
          ? null
          : `${collectionName}/${report.content_owner_uid}/${report.content_id}/`;
        if (action === 'delete') transaction.delete(targetReference);
        transaction.update(reportReference, {
          status: action === 'dismiss' ? 'dismissed' : 'resolved',
          reviewed_by: adminUid,
          reviewed_at: FieldValue.serverTimestamp(),
        });
        transaction.create(logReference, {
          actor_uid: adminUid,
          action: action === 'delete' ? 'content_deleted' : 'report_dismissed',
          target_uid: report.content_owner_uid,
          report_id: reportId,
          content_type: report.content_type,
          content_id: report.content_id,
          created_at: FieldValue.serverTimestamp(),
          expires_at: new Date(
              Date.now() + CHAT_ADMIN_ACTION_RETENTION_MS,
          ),
        });
      });

      if (action === 'delete' && targetReference) {
        await db.recursiveDelete(targetReference);
        if (storagePrefix) {
          try {
            await getStorage().bucket().deleteFiles({
              prefix: storagePrefix,
            });
          } catch (error) {
            console.error('Reported content storage cleanup failed:', error);
            return { completed: true, storageCleanupFailed: true };
          }
        }
      }

      return { completed: true, storageCleanupFailed: false };
    },
);

exports.getChatAdminActions = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
      requireChatAdmin(request);
      const snapshot = await getFirestore()
          .collection('chat_admin_actions')
          .orderBy('created_at', 'desc')
          .limit(100)
          .get();
      return {
        actions: snapshot.docs.map((document) => {
          const data = document.data();
          return {
            id: document.id,
            actorUid: data.actor_uid,
            action: data.action,
            targetUid: data.target_uid,
            reportId: data.report_id,
            createdAt: data.created_at?.toDate?.().toISOString() ?? null,
          };
        }),
      };
    },
);

exports.clearPublicChat = onCall(
    {
      ...PUBLIC_CALLABLE_OPTIONS,
      timeoutSeconds: 540,
      memory: '1GiB',
    },
    async (request) => {
      requireUser(request);
      if (request.auth.token.admin !== true) {
        throw new HttpsError(
            'permission-denied',
            'Genel sohbeti sıfırlamak için yönetici yetkisi gerekiyor.',
        );
      }

      const deletedCount = await deleteAllPublicChatMessages(
          getFirestore(),
          450,
      );
      return { deletedCount };
    },
);

function validateReservationId(reservationId) {
  if (typeof reservationId !== 'string' ||
      !/^[A-Za-z0-9_-]{10,128}$/.test(reservationId)) {
    throw new HttpsError('invalid-argument', 'Geçersiz kota işlemi.');
  }
}

function safeCount(value) {
  return Number.isSafeInteger(value) && value >= 0 ? value : 0;
}

function quotaResult(usage, date) {
  return {
    date,
    rooms: safeCount(usage.rooms),
    ai: safeCount(usage.ai),
  };
}

exports.joinChatRoom = onCall(
    { ...PUBLIC_CALLABLE_OPTIONS, enforceAppCheck: true },
    async (request) => {
      const uid = requireUser(request);
      const { roomId, passwordHash = '' } = request.data ?? {};
      if (
        typeof roomId !== 'string' ||
        !/^[A-Za-z0-9_-]{1,128}$/.test(roomId) ||
        typeof passwordHash !== 'string' ||
        (passwordHash !== '' && !isValidRoomPasswordHash(passwordHash))
      ) {
        throw new HttpsError('invalid-argument', 'Geçersiz oda giriş bilgisi.');
      }

      const db = getFirestore();
      const roomReference = db.collection('chat_rooms').doc(roomId);
      const listingReference = db.collection('chat_room_listings').doc(roomId);
      const memberReference = roomReference.collection('members').doc(uid);
      const accessReference = roomReference.collection('private').doc('access');
      const attemptsReference = db
          .collection('users')
          .doc(uid)
          .collection('room_join_attempts')
          .doc(roomId);

      const result = await db.runTransaction(async (transaction) => {
        const [
          roomSnapshot,
          listingSnapshot,
          memberSnapshot,
          attemptsSnapshot,
        ] = await Promise.all([
          transaction.get(roomReference),
          transaction.get(listingReference),
          transaction.get(memberReference),
          transaction.get(attemptsReference),
        ]);
        if (!roomSnapshot.exists || !listingSnapshot.exists) {
          return { status: 'not-found' };
        }

        const room = roomSnapshot.data();
        const listing = listingSnapshot.data();
        const currentMembers = room.member_ids;
        const isAdmin = request.auth.token.admin === true;
        const isPrivileged = isAdmin || room.owner_id === uid;
        const expiresAt = room.expires_at?.toDate?.() ?? room.expires_at;
        if (
          room.schema_version !== 2 ||
          typeof room.owner_id !== 'string' ||
          typeof room.is_protected !== 'boolean' ||
          !(expiresAt instanceof Date) ||
          expiresAt.getTime() <= Date.now()
        ) {
          return { status: 'not-available' };
        }
        if (memberSnapshot.exists) return { status: 'joined' };
        if (
          !Array.isArray(currentMembers) ||
          currentMembers.includes(uid) ||
          !currentMembers.includes(room.owner_id) ||
          !Number.isSafeInteger(room.active_users_count) ||
          room.active_users_count !== currentMembers.length ||
          listing.active_users_count !== room.active_users_count ||
          listing.owner_id !== room.owner_id
        ) {
          return { status: 'not-available' };
        }

        const now = new Date();
        const currentAttempts = attemptsSnapshot.exists
          ? attemptsSnapshot.data()
          : {};
        const attemptState = getRoomJoinFailureState(currentAttempts, now);
        if (!isPrivileged && attemptState.locked) {
          return { status: 'locked' };
        }

        let acceptedPasswordHash = '';
        if (room.is_protected && !isPrivileged) {
          const accessSnapshot = await transaction.get(accessReference);
          const storedPasswordHash = accessSnapshot.data()?.password_hash;
          const hashesMatch =
            isValidRoomPasswordHash(passwordHash) &&
            isValidRoomPasswordHash(storedPasswordHash) &&
            timingSafeEqual(
              Buffer.from(passwordHash, 'hex'),
              Buffer.from(storedPasswordHash, 'hex'),
            );
          if (!hashesMatch) {
            const nextAttempts = getRoomJoinFailureState(currentAttempts, now);
            transaction.set(attemptsReference, {
              failed_count: nextAttempts.failed_count,
              window_started_at: nextAttempts.window_started_at,
              locked_until: nextAttempts.locked_until,
              updated_at: FieldValue.serverTimestamp(),
            });
            return {
              status: nextAttempts.locked_until ? 'locked' : 'invalid-password',
            };
          }
          acceptedPasswordHash = passwordHash;
        }

        const activeCount = room.active_users_count;
        const maximumUsers = room.max_users;
        if (
          !Number.isSafeInteger(maximumUsers) ||
          maximumUsers < 2 ||
          activeCount >= maximumUsers && !isPrivileged ||
          activeCount >= 51
        ) {
          return { status: 'full' };
        }

        const nextCount = activeCount + 1;
        const timestamp = FieldValue.serverTimestamp();
        transaction.create(memberReference, {
          password_hash: acceptedPasswordHash,
          joined_at: timestamp,
        });
        transaction.update(roomReference, {
          member_ids: [...currentMembers, uid],
          active_users_count: nextCount,
          active_users: `${nextCount} kişi aktif`,
          updated_at: timestamp,
        });
        transaction.update(listingReference, {
          active_users_count: nextCount,
          active_users: `${nextCount} kişi aktif`,
          updated_at: timestamp,
        });
        if (attemptsSnapshot.exists) transaction.delete(attemptsReference);
        return { status: 'joined' };
      });

      if (result.status === 'joined') return { joined: true };
      if (result.status === 'locked') {
        throw new HttpsError(
            'resource-exhausted',
            'Çok fazla hatalı şifre denemesi. 15 dakika sonra tekrar deneyin.',
        );
      }
      if (result.status === 'full') {
        throw new HttpsError('resource-exhausted', 'Sohbet odası dolu.');
      }
      if (result.status === 'not-found') {
        throw new HttpsError('not-found', 'Sohbet odası bulunamadı.');
      }
      throw new HttpsError(
          'permission-denied',
          'Şifre hatalı veya bu odaya giriş yapılamıyor.',
      );
    },
);

exports.proxyGoogleMaps = onCall(
    {
      ...PUBLIC_CALLABLE_OPTIONS,
      enforceAppCheck: true,
      maxInstances: 5,
      secrets: [googleMapsServerApiKey],
      timeoutSeconds: 30,
    },
    async (request) => {
      const mapsRequest = buildGoogleMapsRequest(request.data);
      const apiKey = googleMapsServerApiKey.value();
      if (!apiKey) {
        throw new HttpsError(
            'failed-precondition',
            'Harita servisi henüz yapılandırılmamış.',
        );
      }

      let response;
      try {
        response = await fetch(mapsRequest.url, {
          method: mapsRequest.method,
          headers: {
            'X-Goog-Api-Key': apiKey,
            'X-Goog-FieldMask': mapsRequest.fieldMask,
            ...(mapsRequest.body ? { 'Content-Type': 'application/json' } : {}),
          },
          ...(mapsRequest.body
            ? { body: JSON.stringify(mapsRequest.body) }
            : {}),
          signal: AbortSignal.timeout(20000),
        });
      } catch (error) {
        logger.error('Google Maps proxy request failed.', {
          operation: mapsRequest.operation,
          error: error instanceof Error ? error.message : String(error),
        });
        throw new HttpsError(
            'unavailable',
            'Harita servisine şu anda ulaşılamıyor.',
        );
      }

      if (!response.ok) {
        logger.error('Google Maps proxy returned a non-success status.', {
          operation: mapsRequest.operation,
          status: response.status,
        });
        throw new HttpsError(
            'unavailable',
            'Harita servisi isteği tamamlayamadı.',
        );
      }

      let result;
      try {
        result = await response.json();
      } catch (error) {
        logger.error('Google Maps proxy returned invalid JSON.', {
          operation: mapsRequest.operation,
          error: error instanceof Error ? error.message : String(error),
        });
        throw new HttpsError(
            'internal',
            'Harita servisinden geçersiz yanıt alındı.',
        );
      }
      if (!result || typeof result !== 'object' || Array.isArray(result)) {
        throw new HttpsError(
            'internal',
            'Harita servisinden geçersiz yanıt alındı.',
        );
      }
      return result;
    },
);

exports.reserveDailyQuota = onCall(PUBLIC_CALLABLE_OPTIONS, async (request) => {
  const uid = requireUser(request);
  const { kind, reservationId } = request.data ?? {};
  validateReservationId(reservationId);
  if (kind !== 'room' && kind !== 'ai') {
    throw new HttpsError('invalid-argument', 'Geçersiz kullanım türü.');
  }

  const db = getFirestore();
  const userReference = db.collection('users').doc(uid);
  const usageDate = getDailyQuotaDate();
  const usageReference = userReference
      .collection('daily_usage')
      .doc(usageDate);
  const reservationReference = userReference
      .collection('quota_reservations')
      .doc(reservationId);
  const roomReference = kind === 'room'
    ? db.collection('chat_rooms').doc(reservationId)
    : null;

  return db.runTransaction(async (transaction) => {
    const [profileSnapshot, usageSnapshot, reservationSnapshot, roomSnapshot] =
      await Promise.all([
        transaction.get(userReference),
        transaction.get(usageReference),
        transaction.get(reservationReference),
        roomReference ? transaction.get(roomReference) : Promise.resolve(null),
      ]);
    if (!profileSnapshot.exists) {
      throw new HttpsError('failed-precondition', 'Profil bulunamadı.');
    }
    if (reservationSnapshot.exists || roomSnapshot?.exists) {
      throw new HttpsError('already-exists', 'Bu kota işlemi daha önce kullanıldı.');
    }

    const usage = usageSnapshot.data() ?? {};
    const trustedUsage = usage.quota_version === 1;
    const isAdmin = kind === 'room' && request.auth.token.admin === true;
    const quota = getDailyQuota(kind);
    const currentCount = trustedUsage ? safeCount(usage[quota.field]) : 0;
    const source = getQuotaReservationSource(
        isAdmin,
        currentCount,
        quota.limit,
    );
    if (source === null) {
      throw new HttpsError(
          'resource-exhausted',
          'Günlük kullanım hakkınız doldu.',
      );
    }
    const nextCount = source === 'daily' ? currentCount + 1 : currentCount;

    const nextUsage = trustedUsage
      ? { ...usage, date: usageDate, quota_version: 1 }
      : { date: usageDate, rooms: 0, ai: 0, quota_version: 1 };
    if (source !== 'admin') {
      nextUsage.updated_at = FieldValue.serverTimestamp();
    }
    if (source === 'daily') nextUsage[quota.field] = nextCount;
    if (source !== 'admin') {
      transaction.set(usageReference, nextUsage, { merge: true });
    }
    transaction.create(reservationReference, {
      uid,
      kind,
      date: usageDate,
      source,
      status: 'pending',
      created_at: FieldValue.serverTimestamp(),
      expires_at: new Date(Date.now() + QUOTA_RESERVATION_LIFETIME_MS),
    });
    return quotaResult(nextUsage, usageDate);
  });
});

exports.completeDailyQuotaReservation = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
  const uid = requireUser(request);
  const { reservationId } = request.data ?? {};
  validateReservationId(reservationId);

  const db = getFirestore();
  const reservationReference = db.collection('users')
      .doc(uid)
      .collection('quota_reservations')
      .doc(reservationId);
  const roomReference = db.collection('chat_rooms').doc(reservationId);
  await db.runTransaction(async (transaction) => {
    const reservation = await transaction.get(reservationReference);
    if (!reservation.exists) {
      throw new HttpsError('not-found', 'Kota işlemi bulunamadı.');
    }
    if (reservation.data().status === 'completed') return;
    if (reservation.data().status !== 'pending') {
      throw new HttpsError('failed-precondition', 'Kota işlemi tamamlanamadı.');
    }
    if (reservation.data().kind === 'room') {
      const room = await transaction.get(roomReference);
      if (!room.exists || room.data().owner_id !== uid) {
        throw new HttpsError('failed-precondition', 'Sohbet odası oluşturulamadı.');
      }
    }
    transaction.update(reservationReference, {
      status: 'completed',
      completed_at: FieldValue.serverTimestamp(),
    });
  });
  return { completed: true };
    },
);

exports.cancelDailyQuotaReservation = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
  const uid = requireUser(request);
  const { reservationId } = request.data ?? {};
  validateReservationId(reservationId);

  const db = getFirestore();
  const userReference = db.collection('users').doc(uid);
  const reservationReference = userReference
      .collection('quota_reservations')
      .doc(reservationId);
  const roomReference = db.collection('chat_rooms').doc(reservationId);
  return db.runTransaction(async (transaction) => {
    const reservationSnapshot = await transaction.get(reservationReference);
    if (!reservationSnapshot.exists) return { released: false };
    const reservation = reservationSnapshot.data();
    if (reservation.status !== 'pending') return { released: false };
    const roomSnapshot = reservation.kind === 'room'
      ? await transaction.get(roomReference)
      : null;
    if (roomSnapshot?.exists) {
      throw new HttpsError(
          'failed-precondition',
          'Oluşturulan sohbet odasının kotası geri alınamaz.',
      );
    }

    const usageReference = userReference
        .collection('daily_usage')
        .doc(reservation.date);
    const usageSnapshot = await transaction.get(usageReference);
    const quota = getDailyQuota(reservation.kind);
    if (reservation.source === 'daily' && usageSnapshot.exists) {
      const usage = usageSnapshot.data();
      transaction.set(usageReference, {
        [quota.field]: Math.max(0, safeCount(usage[quota.field]) - 1),
        updated_at: FieldValue.serverTimestamp(),
      }, { merge: true });
    }
    transaction.delete(reservationReference);
    return { released: true };
  });
    },
);

async function deleteQueryDocuments(query, db) {
  let deleted = 0;
  while (true) {
    const snapshot = await query.limit(PAGE_SIZE).get();
    if (snapshot.empty) return deleted;
    await Promise.all(snapshot.docs.map((document) => db.recursiveDelete(document.ref)));
    deleted += snapshot.size;
  }
}

async function deleteAuthoredMessages(db, uid) {
  let deleted = 0;
  while (true) {
    const snapshot = await db
        .collectionGroup('messages')
        .where('sender_id', '==', uid)
        .limit(PAGE_SIZE)
        .get();
    if (snapshot.empty) return deleted;
    const batch = db.batch();
    for (const document of snapshot.docs) batch.delete(document.ref);
    await batch.commit();
    deleted += snapshot.size;
  }
}

async function deleteLegacyAuthoredMessages(db, uid) {
  let cursor = null;
  while (true) {
    let query = db
        .collection('chat_rooms')
        .orderBy(FieldPath.documentId())
        .limit(PAGE_SIZE);
    if (cursor) query = query.startAfter(cursor);
    const snapshot = await query.get();
    if (snapshot.empty) return;

    const batch = db.batch();
    let updates = 0;
    for (const room of snapshot.docs) {
      const messages = room.data().messages;
      if (!Array.isArray(messages)) continue;
      const remaining = messages.filter((message) =>
        message?.sender_id !== uid && message?.senderId !== uid,
      );
      if (remaining.length === messages.length) continue;
      batch.update(room.ref, { messages: remaining });
      updates++;
    }
    if (updates > 0) await batch.commit();
    cursor = snapshot.docs[snapshot.docs.length - 1];
  }
}

async function removeRoomMemberships(db, uid) {
  while (true) {
    const snapshot = await db
        .collection('chat_rooms')
        .where('member_ids', 'array-contains', uid)
        .limit(PAGE_SIZE)
        .get();
    if (snapshot.empty) return;

    await Promise.all(snapshot.docs.map(async (roomDocument) => {
      const roomReference = roomDocument.ref;
      const memberReference = roomReference.collection('members').doc(uid);
      const listingReference = db.collection('chat_room_listings').doc(roomDocument.id);

      await db.runTransaction(async (transaction) => {
        const [room, member, listing] = await Promise.all([
          transaction.get(roomReference),
          transaction.get(memberReference),
          transaction.get(listingReference),
        ]);
        if (!room.exists || room.data().owner_id === uid) return;

        const currentMembers = Array.isArray(room.data().member_ids)
            ? room.data().member_ids
            : [];
        const nextMembers = currentMembers.filter((memberId) => memberId !== uid);
        if (member.exists) transaction.delete(memberReference);
        if (nextMembers.length === currentMembers.length) return;

        const activeUsers = `${nextMembers.length} kişi aktif`;
        const updatedAt = FieldValue.serverTimestamp();
        transaction.update(roomReference, {
          member_ids: nextMembers,
          active_users_count: nextMembers.length,
          active_users: activeUsers,
          updated_at: updatedAt,
        });
        if (listing.exists) {
          transaction.update(listingReference, {
            active_users_count: nextMembers.length,
            active_users: activeUsers,
            updated_at: updatedAt,
          });
        }
      });
    }));
  }
}

async function deleteRoadFeedback(db, uid) {
  let cursor = null;
  while (true) {
    let query = db
        .collection('road_reports')
        .orderBy(FieldPath.documentId())
        .limit(PAGE_SIZE);
    if (cursor) query = query.startAfter(cursor);
    const snapshot = await query.get();
    if (snapshot.empty) return;

    const batch = db.batch();
    for (const report of snapshot.docs) {
      batch.delete(report.ref.collection('feedback').doc(uid));
    }
    await batch.commit();
    cursor = snapshot.docs[snapshot.docs.length - 1];
  }
}

async function deleteCommunityPlaceReviews(db, uid) {
  let cursor = null;
  while (true) {
    let query = db
        .collection('community_places')
        .orderBy(FieldPath.documentId())
        .limit(PAGE_SIZE);
    if (cursor) query = query.startAfter(cursor);
    const snapshot = await query.get();
    if (snapshot.empty) return;

    const batch = db.batch();
    for (const place of snapshot.docs) {
      batch.delete(place.ref.collection('reviews').doc(uid));
    }
    await batch.commit();
    cursor = snapshot.docs[snapshot.docs.length - 1];
  }
}

async function deleteListingViews(db, uid) {
  for (const collectionName of [
    'property_listings',
    'lost_pet_reports',
    'pet_adoption_listings',
  ]) {
    let cursor = null;
    while (true) {
      let query = db
          .collection(collectionName)
          .orderBy(FieldPath.documentId())
          .limit(PAGE_SIZE);
      if (cursor) query = query.startAfter(cursor);
      const snapshot = await query.get();
      if (snapshot.empty) break;

      const batch = db.batch();
      for (const listing of snapshot.docs) {
        batch.delete(listing.ref.collection('_views').doc(uid));
      }
      await batch.commit();
      cursor = snapshot.docs[snapshot.docs.length - 1];
    }
  }
}

async function archiveListingConversation(db, conversationReference, uid) {
  const snapshot = await conversationReference.get();
  if (!snapshot.exists) return;

  const data = snapshot.data();
  const participantUids = Array.isArray(data.participant_uids)
    ? data.participant_uids
    : [data.owner_uid, data.contact_uid].filter(
        (participantUid) => typeof participantUid === 'string',
    );
  const remainingUids = participantUids.filter(
      (participantUid) => participantUid !== uid,
  );
  if (remainingUids.length === 0) {
    await db.recursiveDelete(conversationReference);
    return;
  }

  let archiveId = data.account_deletion_archive_id;
  if (typeof archiveId !== 'string' || archiveId.length === 0) {
    archiveId = db.collection('listing_conversations').doc().id;
    await conversationReference.update({
      account_deletion_archive_id: archiveId,
    });
  }

  const archiveReference = db
      .collection('listing_conversations')
      .doc(archiveId);
  const archivedData = {
    ...data,
    participant_uids: remainingUids,
    listing_id: '',
    listing_title: 'İlan bilgisi kaldırıldı',
    last_message: '',
    last_message_sender_uid: '',
    closed: true,
    closed_at: FieldValue.serverTimestamp(),
    updated_at: FieldValue.serverTimestamp(),
  };
  delete archivedData.account_deletion_archive_id;
  delete archivedData.listing_price;
  for (const [uidField, nameField] of [
    ['owner_uid', 'owner_name'],
    ['contact_uid', 'contact_name'],
  ]) {
    if (archivedData[uidField] === uid) {
      archivedData[uidField] = 'deleted_account';
      archivedData[nameField] = 'Silinmiş hesap';
    }
  }
  if (data.owner_uid === uid) archivedData.owner_hidden = false;
  if (data.contact_uid === uid) archivedData.contact_hidden = false;
  await archiveReference.set(archivedData);

  while (true) {
    const messages = await conversationReference
        .collection('messages')
        .orderBy(FieldPath.documentId())
        .limit(PAGE_SIZE)
        .get();
    if (messages.empty) break;

    const batch = db.batch();
    for (const message of messages.docs) {
      const messageData = message.data();
      const senderUid = messageData.sender_uid
        ?? messageData.sender_id
        ?? messageData.senderId;
      if (senderUid !== uid) {
        batch.set(
            archiveReference.collection('messages').doc(message.id),
            messageData,
        );
      }
      batch.delete(message.ref);
    }
    await batch.commit();
  }

  await db.recursiveDelete(conversationReference);
}

async function deleteListingConversations(db, uid) {
  while (true) {
    const snapshot = await db
        .collection('listing_conversations')
        .where('participant_uids', 'array-contains', uid)
        .limit(PAGE_SIZE)
        .get();
    if (snapshot.empty) return;
    for (const conversation of snapshot.docs) {
      await archiveListingConversation(db, conversation.ref, uid);
    }
  }
}

async function deleteUserData(uid) {
  const db = getFirestore();

  await deleteQueryDocuments(
      db.collection('chat_rooms').where('owner_id', '==', uid),
      db,
  );
  await removeRoomMemberships(db, uid);
  await deleteListingConversations(db, uid);
  await deleteListingViews(db, uid);
  await deleteCommunityPlaceReviews(db, uid);

  const ownedCollections = [
    ['property_listings', 'owner_uid'],
    ['lost_pet_reports', 'owner_uid'],
    ['pet_adoption_listings', 'owner_uid'],
    ['road_reports', 'user_id'],
    ['community_places', 'owner_uid'],
    ['chat_room_listings', 'owner_id'],
    ['public_chat_messages', 'senderId'],
    ['public_chat_messages', 'sender_id'],
    ['chat_message_reports', 'reported_by'],
    ['chat_message_reports', 'sender_id'],
    ['content_reports', 'reported_by'],
    ['content_reports', 'content_owner_uid'],
    ['explore_highlights', 'created_by'],
    ['public_routes', 'owner_uid'],
  ];
  for (const [collectionName, ownerField] of ownedCollections) {
    await deleteQueryDocuments(
        db.collection(collectionName).where(ownerField, '==', uid),
        db,
    );
  }

  await deleteLegacyAuthoredMessages(db, uid);
  await deleteAuthoredMessages(db, uid);
  await deleteRoadFeedback(db, uid);
  await db.recursiveDelete(db.collection('users').doc(uid));
  await Promise.all([
    db.collection('public_user_profiles').doc(uid).delete(),
    db.collection('chat_user_moderation').doc(uid).delete(),
    db.collection('chat_message_rate_limits').doc(uid).delete(),
  ]);

  const bucket = getStorage().bucket();
  const storagePrefixes = [
    `profile_photos/${uid}/`,
    ...[
      'property_listings',
      'lost_pet_reports',
      'pet_adoption_listings',
      'community_places',
    ].map((collectionName) => `${collectionName}/${uid}/`),
  ];
  await Promise.all(
      storagePrefixes.map((prefix) => bucket.deleteFiles({ prefix })),
  );
}

exports.deleteAccount = onCall(
    { ...PUBLIC_CALLABLE_OPTIONS, timeoutSeconds: 540, memory: '1GiB' },
    async (request) => {
      if (!request.auth) {
        throw new HttpsError('unauthenticated', 'Oturum açmanız gerekiyor.');
      }
      if (!hasRecentAuthentication(request.auth.token.auth_time)) {
        throw new HttpsError(
            'failed-precondition',
            'Hesap silme için yakın zamanda yeniden giriş yapın.',
        );
      }

      const uid = request.auth.uid;
      try {
        await deleteUserData(uid);
        await getAuth().deleteUser(uid);
        return { deleted: true };
      } catch (error) {
        console.error('Account deletion failed.', { uid, message: error.message });
        throw new HttpsError(
            'internal',
            'Hesap verileri silinemedi. İşlem güvenle tekrar denenebilir.',
        );
      }
    },
);

exports.recordPropertyListingView = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Oturum açmanız gerekiyor.');
  }

  const listingId = request.data?.listingId;
  if (typeof listingId !== 'string' || listingId.length === 0 ||
      listingId.length > 128 || listingId.includes('/')) {
    throw new HttpsError('invalid-argument', 'Geçersiz ilan kimliği.');
  }

  const listingReference = getFirestore()
      .collection('property_listings')
      .doc(listingId);
  const viewerReference = listingReference
      .collection('_views')
      .doc(request.auth.uid);
  let viewCount = 0;

  await getFirestore().runTransaction(async (transaction) => {
    const listing = await transaction.get(listingReference);
    if (!listing.exists || listing.data().status !== 'active') {
      throw new HttpsError('not-found', 'Yayındaki ilan bulunamadı.');
    }

    const currentCount = listing.data().view_count;
    viewCount = Number.isSafeInteger(currentCount) && currentCount >= 0
        ? currentCount
        : 0;
    if (listing.data().owner_uid === request.auth.uid) return;

    const existingView = await transaction.get(viewerReference);
    if (existingView.exists) return;

    viewCount++;
    transaction.create(viewerReference, {
      created_at: FieldValue.serverTimestamp(),
    });
    transaction.set(listingReference, { view_count: viewCount }, { merge: true });
  });

  return { viewCount };
    },
);

exports.deletePropertyListing = onCall(
    PUBLIC_CALLABLE_OPTIONS,
    async (request) => {
  if (!request.auth) {
    throw new HttpsError('unauthenticated', 'Oturum açmanız gerekiyor.');
  }

  const listingId = request.data?.listingId;
  if (typeof listingId !== 'string' || listingId.length === 0 ||
      listingId.length > 128 || listingId.includes('/')) {
    throw new HttpsError('invalid-argument', 'Geçersiz ilan kimliği.');
  }

  const db = getFirestore();
  const listingReference = db.collection('property_listings').doc(listingId);
  const listing = await listingReference.get();
  if (!listing.exists) return { deleted: true };
  if (listing.data().owner_uid !== request.auth.uid) {
    throw new HttpsError('permission-denied', 'Bu ilanı silme yetkiniz yok.');
  }

  await getStorage().bucket().deleteFiles({
    prefix: `property_listings/${request.auth.uid}/${listingId}/`,
      },
  );
  await db.recursiveDelete(listingReference);
  return { deleted: true };
});

async function deleteExpiredRooms(db, cutoff) {
  let deleted = 0;
  while (true) {
    const snapshot = await db
        .collection('chat_rooms')
        .where('expires_at', '<=', cutoff)
        .orderBy('expires_at')
        .limit(PAGE_SIZE)
        .get();
    if (snapshot.empty) return deleted;

    for (const room of snapshot.docs) {
      await db.recursiveDelete(room.ref);
      await db.collection('chat_room_listings').doc(room.id).delete();
      deleted++;
    }
  }
}

async function deleteExpiredDocuments(db, collectionName, fieldName, cutoff) {
  let deleted = 0;
  while (true) {
    const snapshot = await db
        .collection(collectionName)
        .where(fieldName, '<=', cutoff)
        .orderBy(fieldName)
        .limit(PAGE_SIZE)
        .get();
    if (snapshot.empty) return deleted;

    const batch = db.batch();
    for (const document of snapshot.docs) batch.delete(document.ref);
    await batch.commit();
    deleted += snapshot.size;
  }
}

async function cleanupExpiredQuotaReservations(db = getFirestore(), now = new Date()) {
  const snapshot = await db
      .collectionGroup('quota_reservations')
      .where('expires_at', '<=', now)
      .limit(PAGE_SIZE)
      .get();
  let cleaned = 0;

  for (const candidate of snapshot.docs) {
    const didClean = await db.runTransaction(async (transaction) => {
      const reservationSnapshot = await transaction.get(candidate.ref);
      if (!reservationSnapshot.exists) return false;
      const reservation = reservationSnapshot.data();
      const expiresAt = reservation.expires_at?.toDate?.()
          ?? reservation.expires_at;
      if (!(expiresAt instanceof Date) ||
          expiresAt > now) {
        return false;
      }
        if (reservation.status === 'completed') {
        transaction.delete(candidate.ref);
        return true;
      }
      if (reservation.status !== 'pending') return false;
        if (reservation.kind !== 'room' && reservation.kind !== 'ai') {
          transaction.delete(candidate.ref);
          return true;
        }

      const userReference = candidate.ref.parent.parent;
      if (!userReference) return false;
      const roomReference = db.collection('chat_rooms').doc(candidate.id);
      const usageReference = userReference
          .collection('daily_usage')
          .doc(reservation.date);
      const [roomSnapshot, usageSnapshot] = await Promise.all([
        reservation.kind === 'room'
          ? transaction.get(roomReference)
          : Promise.resolve(null),
        transaction.get(usageReference),
      ]);
      if (!roomSnapshot?.exists) {
        const quota = getDailyQuota(reservation.kind);
        if (reservation.source === 'daily' && usageSnapshot.exists) {
          const usage = usageSnapshot.data();
          transaction.set(usageReference, {
            [quota.field]: Math.max(0, safeCount(usage[quota.field]) - 1),
            updated_at: FieldValue.serverTimestamp(),
          }, { merge: true });
        }
      }
      transaction.delete(candidate.ref);
      return true;
    });
    if (didClean) cleaned++;
  }

  return cleaned;
}

async function cleanupExpiredChatData(db = getFirestore(), now = new Date()) {
  const cutoffs = getRetentionCutoffs(now);
  const expiredRooms = await deleteExpiredRooms(
      db,
      cutoffs.roomsExpiresAtOrBefore,
  );
  const expiredListings = await deleteExpiredDocuments(
      db,
      'chat_room_listings',
      'expires_at',
      cutoffs.roomsExpiresAtOrBefore,
  );
  const oldPublicMessages = await deleteExpiredDocuments(
      db,
      'public_chat_messages',
      'createdAt',
      cutoffs.publicMessagesCreatedAtOrBefore,
  );
  const expiredDrivingHistory = await deleteExpiredUserHistory(
      db,
      'driving_history',
      now,
      PAGE_SIZE,
  );
  const expiredRouteHistory = await deleteExpiredUserHistory(
      db,
      'route_history',
      now,
      PAGE_SIZE,
  );
  const expiredChatModerationEvents = await deleteExpiredDocuments(
      db,
      'chat_message_moderation_events',
      'expires_at',
      now,
  );
  const expiredChatAdminActions = await deleteExpiredDocuments(
      db,
      'chat_admin_actions',
      'expires_at',
      now,
  );
  const expiredQuotaReservations = await cleanupExpiredQuotaReservations(db, now);

  return {
    expiredRooms,
    expiredListings,
    oldPublicMessages,
    expiredDrivingHistory,
    expiredRouteHistory,
    expiredChatModerationEvents,
    expiredChatAdminActions,
    expiredQuotaReservations,
  };
}

exports.cleanupExpiredChatData = onSchedule(
    {
      schedule: 'every 60 minutes',
      timeZone: 'Etc/UTC',
      timeoutSeconds: 540,
      memory: '1GiB',
      maxInstances: 1,
    },
    async () => {
      const result = await cleanupExpiredChatData();
      console.log('Expired chat data cleanup complete.', result);
      return result;
    },
);

exports.deleteUserData = deleteUserData;
exports.cleanupExpiredChatDataHandler = cleanupExpiredChatData;