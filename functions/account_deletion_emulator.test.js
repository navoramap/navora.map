const assert = require('node:assert/strict');
const { test } = require('node:test');

const emulatorsAvailable = Boolean(
  process.env.FIRESTORE_EMULATOR_HOST
  && process.env.FIREBASE_STORAGE_EMULATOR_HOST,
);

test('deleteUserData removes linked records and archives the surviving chat', {
  skip: !emulatorsAvailable,
}, async () => {
  const { getFirestore } = require('firebase-admin/firestore');
  const { getStorage } = require('firebase-admin/storage');
  const { deleteUserData } = require('./index');
  const db = getFirestore();
  const bucket = getStorage().bucket();
  const uid = `deletion-target-${Date.now()}`;
  const survivorUid = `chat-survivor-${Date.now()}`;
  const secondSurvivorUid = `second-survivor-${Date.now()}`;
  const originalConversationId = `listing-chat-${uid}`;
  const avatarPath = `profile_photos/${uid}/avatar`;

  await Promise.all([
    db.collection('users').doc(uid).collection('saved_routes')
        .doc('route').set({ title: 'Private route' }),
    db.collection('public_user_profiles').doc(uid)
        .set({ display_name: 'Deleted user' }),
    db.collection('public_routes').doc(`route-${uid}`)
        .set({ owner_uid: uid, title: 'Public route' }),
    db.collection('community_places').doc('retained-place')
        .set({ owner_uid: 'place-owner' }),
    db.collection('community_places').doc('retained-place')
        .collection('reviews').doc(uid).set({ uid, comment: 'Review' }),
    db.collection('content_reports').doc(`report-${uid}`)
        .set({ reported_by: uid, content_owner_uid: 'someone-else' }),
    db.collection('content_reports').doc(`owned-content-report-${uid}`)
        .set({ reported_by: 'someone-else', content_owner_uid: uid }),
    db.collection('chat_message_reports').doc(`chat-report-${uid}`)
        .set({ reported_by: 'someone-else', sender_id: uid }),
    db.collection('chat_user_moderation').doc(uid)
        .set({ muted_until: new Date() }),
    db.collection('chat_message_rate_limits').doc(uid)
        .set({ count: 3 }),
    db.collection('public_chat_messages').doc(`message-${uid}`)
        .set({ senderId: uid, text: 'Public message' }),
    db.collection('public_chat_messages').doc(`legacy-message-${uid}`)
        .set({ sender_id: uid, text: 'Legacy public message' }),
    ...[
      'property_listings',
      'lost_pet_reports',
      'pet_adoption_listings',
    ].map((collectionName) => {
      const listing = db.collection(collectionName).doc(`listing-${uid}`);
      return Promise.all([
        listing.set({ owner_uid: 'listing-owner' }),
        listing.collection('_views').doc(uid).set({ created_at: new Date() }),
      ]);
    }),
  ]);
  await bucket.file(avatarPath).save(Buffer.from('avatar'), {
    resumable: false,
  });

  const conversation = db.collection('listing_conversations')
      .doc(originalConversationId);
  await conversation.set({
    listing_collection: 'property_listings',
    listing_id: `listing-${uid}`,
    listing_title: 'Private listing title',
    listing_price: 25000,
    owner_uid: uid,
    owner_name: 'Deleted user',
    contact_uid: survivorUid,
    contact_name: 'Survivor',
    participant_uids: [uid, survivorUid],
    last_message: 'Private final message',
    last_message_sender_uid: uid,
    owner_hidden: true,
    contact_hidden: true,
    created_at: new Date(),
    updated_at: new Date(),
  });
  await Promise.all([
    conversation.collection('messages').doc('deleted-message').set({
      sender_uid: uid,
      sender_name: 'Deleted user',
      text: 'Remove this message',
      created_at: new Date(),
    }),
    conversation.collection('messages').doc('survivor-message').set({
      sender_uid: survivorUid,
      sender_name: 'Survivor',
      text: 'Keep this message',
      created_at: new Date(),
    }),
  ]);
  const contactConversation = db.collection('listing_conversations')
      .doc(`listing-chat-contact-${uid}`);
  await contactConversation.set({
    listing_collection: 'pet_adoption_listings',
    listing_id: `adoption-${uid}`,
    listing_title: 'Second private listing',
    owner_uid: secondSurvivorUid,
    owner_name: 'Second survivor',
    contact_uid: uid,
    contact_name: 'Deleted user',
    participant_uids: [secondSurvivorUid, uid],
    last_message: 'Remove this preview',
    last_message_sender_uid: uid,
    owner_hidden: true,
    contact_hidden: true,
    created_at: new Date(),
    updated_at: new Date(),
  });
  await Promise.all([
    contactConversation.collection('messages').doc('deleted-contact-message')
        .set({
          sender_uid: uid,
          sender_name: 'Deleted user',
          text: 'Remove this contact message',
          created_at: new Date(),
        }),
    contactConversation.collection('messages').doc('owner-message').set({
      sender_uid: secondSurvivorUid,
      sender_name: 'Second survivor',
      text: 'Keep this owner message',
      created_at: new Date(),
    }),
  ]);

  await deleteUserData(uid);

  assert.equal((await db.collection('users').doc(uid).get()).exists, false);
  assert.equal(
      (await db.collection('public_user_profiles').doc(uid).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('public_routes').doc(`route-${uid}`).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('community_places').doc('retained-place')
          .collection('reviews').doc(uid).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('content_reports').doc(`report-${uid}`).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('content_reports')
          .doc(`owned-content-report-${uid}`).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('chat_message_reports')
          .doc(`chat-report-${uid}`).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('chat_user_moderation').doc(uid).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('chat_message_rate_limits').doc(uid).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('public_chat_messages')
          .doc(`message-${uid}`).get()).exists,
      false,
  );
  assert.equal(
      (await db.collection('public_chat_messages')
          .doc(`legacy-message-${uid}`).get()).exists,
      false,
  );
  for (const collectionName of [
    'property_listings',
    'lost_pet_reports',
    'pet_adoption_listings',
  ]) {
    assert.equal(
        (await db.collection(collectionName).doc(`listing-${uid}`)
            .collection('_views').doc(uid).get()).exists,
        false,
    );
  }
  assert.deepEqual(await bucket.file(avatarPath).exists(), [false]);
  assert.equal((await conversation.get()).exists, false);

  const archivedConversations = await db
      .collection('listing_conversations')
      .where('participant_uids', 'array-contains', survivorUid)
      .get();
  assert.equal(archivedConversations.size, 1);
  const archivedConversation = archivedConversations.docs[0];
  const archivedData = archivedConversation.data();
  assert.notEqual(archivedConversation.id, originalConversationId);
  assert.equal(archivedData.closed, true);
  assert.deepEqual(archivedData.participant_uids, [survivorUid]);
  assert.equal(archivedData.owner_uid, 'deleted_account');
  assert.equal(archivedData.owner_name, 'Silinmiş hesap');
  assert.equal(archivedData.owner_hidden, false);
  assert.equal(archivedData.contact_hidden, true);
  assert.equal(archivedData.listing_title, 'İlan bilgisi kaldırıldı');
  assert.equal(archivedData.listing_id, '');
  assert.equal(Object.hasOwn(archivedData, 'listing_price'), false);
  assert.equal(JSON.stringify(archivedData).includes(uid), false);

  const archivedMessages = await archivedConversation.ref
      .collection('messages')
      .get();
  assert.equal(archivedMessages.size, 1);
  assert.equal(archivedMessages.docs[0].id, 'survivor-message');
  assert.equal(archivedMessages.docs[0].data().sender_uid, survivorUid);
  assert.equal(archivedMessages.docs[0].data().text, 'Keep this message');

  const archivedContactConversations = await db
      .collection('listing_conversations')
      .where('participant_uids', 'array-contains', secondSurvivorUid)
      .get();
  assert.equal(archivedContactConversations.size, 1);
  const archivedContact = archivedContactConversations.docs[0];
  assert.equal(archivedContact.data().owner_uid, secondSurvivorUid);
  assert.equal(archivedContact.data().contact_uid, 'deleted_account');
  assert.equal(archivedContact.data().owner_hidden, true);
  assert.equal(archivedContact.data().contact_hidden, false);
  const archivedContactMessages = await archivedContact.ref
      .collection('messages')
      .get();
  assert.equal(archivedContactMessages.size, 1);
  assert.equal(archivedContactMessages.docs[0].id, 'owner-message');
  assert.equal(
      archivedContactMessages.docs[0].data().text,
      'Keep this owner message',
  );
});
