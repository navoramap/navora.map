import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

typedef ListingMapNavigationCallback = Future<void> Function(
  String listingCollection,
  String listingId,
);

class ListingConversationService {
  static String conversationId({
    required String listingCollection,
    required String listingId,
    required String ownerUid,
    required String contactUid,
  }) {
    final users = [ownerUid, contactUid]..sort();
    return '${listingCollection}_${listingId}_${users[0]}_${users[1]}';
  }

  static Future<DocumentReference<Map<String, dynamic>>> openOrCreate({
    required FirebaseFirestore firestore,
    required String listingCollection,
    required String listingId,
    required String listingTitle,
    required String ownerUid,
    required String contactUid,
    required String contactName,
    num? listingPrice,
  }) async {
    if (ownerUid.isEmpty ||
        contactUid.isEmpty ||
        ownerUid == contactUid ||
        listingId.isEmpty) {
      throw ArgumentError('İlan sohbeti için katılımcı bilgileri geçersiz.');
    }

    final conversation = firestore
        .collection('listing_conversations')
        .doc(
          conversationId(
            listingCollection: listingCollection,
            listingId: listingId,
            ownerUid: ownerUid,
            contactUid: contactUid,
          ),
        );

    await firestore.runTransaction((transaction) async {
      final existing = await transaction.get(conversation);
      final normalizedContactName = contactName.trim();
      if (existing.exists) {
        final updates = <String, dynamic>{};
        if (existing.data()?['contact_hidden'] == true) {
          updates['contact_hidden'] = false;
        }
        if (normalizedContactName.isNotEmpty &&
            existing.data()?['contact_name'] != normalizedContactName) {
          updates['contact_name'] = normalizedContactName.length > 120
              ? normalizedContactName.substring(0, 120)
              : normalizedContactName;
        }
        if (listingPrice != null &&
            existing.data()?['listing_price'] != listingPrice) {
          updates['listing_price'] = listingPrice;
        }
        if (updates.isNotEmpty) transaction.update(conversation, updates);
        return;
      }
      final conversationData = <String, dynamic>{
        'listing_collection': listingCollection,
        'listing_id': listingId,
        'listing_title': listingTitle,
        'owner_uid': ownerUid,
        'contact_uid': contactUid,
        if (normalizedContactName.isNotEmpty)
          'contact_name': normalizedContactName.length > 120
              ? normalizedContactName.substring(0, 120)
              : normalizedContactName,
        'participant_uids': [ownerUid, contactUid],
        'last_message': '',
        'last_message_sender_uid': '',
        'created_at': FieldValue.serverTimestamp(),
        'updated_at': FieldValue.serverTimestamp(),
      };
      if (listingPrice != null) {
        conversationData['listing_price'] = listingPrice;
      }
      transaction.set(conversation, conversationData);
    });

    return conversation;
  }
}

class ListingChatsPage extends StatelessWidget {
  final String currentUserId;
  final String currentUserName;
  final ListingMapNavigationCallback onOpenListing;

  const ListingChatsPage({
    super.key,
    required this.currentUserId,
    required this.currentUserName,
    required this.onOpenListing,
  });

  Future<void> _hideConversationForCurrentUser({
    required BuildContext context,
    required DocumentReference<Map<String, dynamic>> conversation,
    required bool currentIsOwner,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sohbeti sil?'),
        content: const Text(
          'Sohbet yalnızca senin mesajlar listenden kaldırılacak.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    try {
      await conversation.update({
        currentIsOwner ? 'owner_hidden' : 'contact_hidden': true,
      });
    } on FirebaseException catch (error) {
      debugPrint('İlan sohbeti gizlenemedi (${error.code}): ${error.message}');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sohbet silinemedi. Tekrar deneyin.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final conversations = FirebaseFirestore.instance
        .collection('listing_conversations')
        .where('participant_uids', arrayContains: currentUserId)
        .snapshots();

    return Scaffold(
      appBar: AppBar(title: const Text('İlan mesajları')),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: conversations,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const _ListingChatsMessage(
              icon: Icons.error_outline_rounded,
              title: 'Mesajlar yüklenemedi',
              subtitle: 'Bağlantını kontrol edip tekrar dene.',
            );
          }
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          final documents = snapshot.data?.docs.toList() ?? [];
          documents.removeWhere((document) {
            final data = document.data();
            final currentIsOwner = data['owner_uid'] == currentUserId;
            return currentIsOwner
                ? data['owner_hidden'] == true
                : data['contact_hidden'] == true;
          });
          if (documents.isEmpty) {
            return const _ListingChatsMessage(
              icon: Icons.forum_outlined,
              title: 'Henüz ilan mesajın yok',
              subtitle: 'Emlak veya hayvan ilanlarından ilan sahibiyle iletişime geçebilirsin.',
            );
          }
          documents.sort((first, second) {
            final firstUpdatedAt = first.data()['updated_at'];
            final secondUpdatedAt = second.data()['updated_at'];
            final firstMillis = firstUpdatedAt is Timestamp
                ? firstUpdatedAt.millisecondsSinceEpoch
                : 0;
            final secondMillis = secondUpdatedAt is Timestamp
                ? secondUpdatedAt.millisecondsSinceEpoch
                : 0;
            return secondMillis.compareTo(firstMillis);
          });

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: documents.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final document = documents[index];
              final data = document.data();
              final currentIsOwner = data['owner_uid'] == currentUserId;
              final otherParticipantName = currentIsOwner
                  ? data['contact_name']?.toString().trim() ?? ''
                  : data['owner_name']?.toString().trim() ?? '';
              final otherParticipantUid = currentIsOwner
                  ? data['contact_uid']?.toString() ?? ''
                  : data['owner_uid']?.toString() ?? '';
              final collection = data['listing_collection']?.toString() ?? '';
              final kind = switch (collection) {
                'property_listings' => 'Emlak ilanı',
                'pet_adoption_listings' => 'Sahiplendirme ilanı',
                'lost_pet_reports' => 'Hayvan ilanı',
                _ => 'İlan',
              };
              return Card(
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.16),
                    child: Icon(
                      collection == 'property_listings'
                          ? Icons.home_work_rounded
                          : Icons.pets_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  title: Text(
                    data['listing_title']?.toString() ?? 'İlan sohbeti',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text('$kind · '),
                          Expanded(
                            child: _ParticipantNameLabel(
                              uid: otherParticipantUid,
                              fallbackName: otherParticipantName,
                            ),
                          ),
                        ],
                      ),
                      if (data['closed'] == true)
                        const Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: Text(
                            'Sohbet kapatıldı',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                    ],
                  ),
                  trailing: Icon(
                    data['closed'] == true
                        ? Icons.lock_outline_rounded
                        : Icons.chevron_right_rounded,
                  ),
                  onLongPress: () => _hideConversationForCurrentUser(
                    context: context,
                    conversation: document.reference,
                    currentIsOwner: currentIsOwner,
                  ),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => ListingChatPage(
                        conversation: document.reference,
                        conversationData: data,
                        currentUserId: currentUserId,
                        currentUserName: currentUserName,
                        onOpenListing: onOpenListing,
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class ListingChatPage extends StatefulWidget {
  final DocumentReference<Map<String, dynamic>> conversation;
  final Map<String, dynamic> conversationData;
  final String currentUserId;
  final String currentUserName;
  final ListingMapNavigationCallback onOpenListing;

  const ListingChatPage({
    super.key,
    required this.conversation,
    required this.conversationData,
    required this.currentUserId,
    required this.currentUserName,
    required this.onOpenListing,
  });

  @override
  State<ListingChatPage> createState() => _ListingChatPageState();
}

class _ParticipantNameLabel extends StatefulWidget {
  final String uid;
  final String fallbackName;

  const _ParticipantNameLabel({required this.uid, required this.fallbackName});

  @override
  State<_ParticipantNameLabel> createState() => _ParticipantNameLabelState();
}

class _ParticipantNameLabelState extends State<_ParticipantNameLabel> {
  late Future<String> _name;

  bool _isUsableName(String name) {
    final normalized = name.trim();
    return normalized.isNotEmpty &&
        normalized != 'Kullanıcı' &&
        normalized != 'Ad belirtilmemiş';
  }

  @override
  void initState() {
    super.initState();
    _name = _loadName();
  }

  @override
  void didUpdateWidget(covariant _ParticipantNameLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uid != widget.uid ||
        oldWidget.fallbackName != widget.fallbackName) {
      _name = _loadName();
    }
  }

  Future<String> _loadName() async {
    final fallback = widget.fallbackName.trim();
    if (_isUsableName(fallback)) return fallback;
    if (widget.uid.isEmpty) return 'İsim bulunamadı';

    try {
      final profile = await FirebaseFirestore.instance
          .collection('public_user_profiles')
          .doc(widget.uid)
          .get();
      final name = profile.data()?['display_name']?.toString().trim() ?? '';
      return _isUsableName(name) ? name : 'İsim bulunamadı';
    } catch (error) {
      debugPrint('İlan sohbeti katılımcı adı yüklenemedi: $error');
      return 'İsim yüklenemedi';
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _name,
      builder: (context, snapshot) => Text(
        snapshot.data ?? 'Yükleniyor…',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _ListingChatPageState extends State<ListingChatPage> {
  final TextEditingController _messageController = TextEditingController();
  bool _isSending = false;
  String _otherParticipantName = '';
  late final Future<Map<String, dynamic>?> _listingDetails;

  String get _participantNameField =>
      widget.currentUserId == widget.conversationData['owner_uid']
      ? 'owner_name'
      : 'contact_name';

  String get _displayName {
    final name = widget.currentUserName.trim().isNotEmpty
        ? widget.currentUserName.trim()
        : FirebaseAuth.instance.currentUser?.displayName?.trim() ?? '';
    if (name.isEmpty) return '';
    return name.length > 120 ? name.substring(0, 120) : name;
  }

  String _formatListingPrice(num price) {
    final digits = price.round().toString();
    final groups = <String>[];
    for (var end = digits.length; end > 0; end -= 3) {
      final start = end > 3 ? end - 3 : 0;
      groups.insert(0, digits.substring(start, end));
    }
    return '${groups.join('.')} TL';
  }

  @override
  void initState() {
    super.initState();
    _listingDetails = _loadListingDetails();
    _saveParticipantName();
    _loadOtherParticipantName();
  }

  Future<Map<String, dynamic>?> _loadListingDetails() async {
    final collection =
        widget.conversationData['listing_collection']?.toString() ?? '';
    final listingId = widget.conversationData['listing_id']?.toString() ?? '';
    if (collection.isEmpty || listingId.isEmpty) return null;

    final document = await FirebaseFirestore.instance
        .collection(collection)
        .doc(listingId)
        .get();
    if (!document.exists) return null;
    return {...?document.data(), 'id': document.id, 'collection': collection};
  }

  Future<void> _loadOtherParticipantName() async {
    final isCurrentUserOwner =
        widget.currentUserId == widget.conversationData['owner_uid'];
    final otherParticipantUid = isCurrentUserOwner
        ? widget.conversationData['contact_uid']?.toString() ?? ''
        : widget.conversationData['owner_uid']?.toString() ?? '';
    final storedName = isCurrentUserOwner
        ? widget.conversationData['contact_name']?.toString().trim() ?? ''
        : widget.conversationData['owner_name']?.toString().trim() ?? '';
    if (storedName.isNotEmpty) {
      if (mounted) setState(() => _otherParticipantName = storedName);
      return;
    }
    if (otherParticipantUid.isEmpty) return;

    try {
      final profile = await FirebaseFirestore.instance
          .collection('public_user_profiles')
          .doc(otherParticipantUid)
          .get();
      final name = profile.data()?['display_name']?.toString().trim() ?? '';
      if (mounted && name.isNotEmpty) {
        setState(() => _otherParticipantName = name);
      }
    } catch (error) {
      debugPrint('Sohbet katılımcı adı alınamadı: $error');
    }
  }

  Future<void> _saveParticipantName() async {
    final name = _displayName;
    if (name.isEmpty ||
        widget.conversationData[_participantNameField] == name) {
      return;
    }
    try {
      await widget.conversation.update({_participantNameField: name});
    } catch (error) {
      debugPrint('İlan sohbeti profil adı kaydedilemedi: $error');
    }
  }

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _sendMessage() async {
    final text = _messageController.text.trim();
    if (text.isEmpty || _isSending) return;
    if (text.length > 2000) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Mesaj çok uzun.')));
      return;
    }

    setState(() => _isSending = true);
    final userName = _displayName;
    final batch = FirebaseFirestore.instance.batch();
    final message = widget.conversation.collection('messages').doc();
    batch.set(message, {
      'sender_uid': widget.currentUserId,
      'sender_name': userName.isEmpty ? 'Ad belirtilmemiş' : userName,
      'text': text,
      'created_at': FieldValue.serverTimestamp(),
    });
    batch.update(widget.conversation, {
      'last_message': text,
      'last_message_sender_uid': widget.currentUserId,
      'updated_at': FieldValue.serverTimestamp(),
      'owner_hidden': false,
      'contact_hidden': false,
      if (userName.isNotEmpty) _participantNameField: userName,
    });

    try {
      await batch.commit();
      _messageController.clear();
    } on FirebaseException catch (error) {
      debugPrint('İlan mesajı gönderilemedi (${error.code}): ${error.message}');
      if (mounted) {
        final message = switch (error.code) {
          'permission-denied' => 'Mesaj gönderme izni reddedildi. Güncel Firestore kurallarını Firebase’e dağıt.',
          'unauthenticated' => 'Oturumun sona ermiş. Yeniden giriş yapıp dene.',
          'unavailable' || 'deadline-exceeded' => 'Firebase bağlantısı kurulamadı. Bağlantını kontrol edip tekrar dene.',
          'resource-exhausted' =>
            'Çok sık mesaj gönderildi. Biraz bekleyip tekrar dene.',
          _ => 'Mesaj gönderilemedi (Firebase: ${error.code}).',
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (error) {
      debugPrint('İlan mesajı gönderilemedi: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Mesaj gönderilemedi. Bağlantını kontrol edip dene.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _showMessageActions(
    QueryDocumentSnapshot<Map<String, dynamic>> message,
  ) async {
    final isOwnMessage =
        message.data()['sender_uid']?.toString() == widget.currentUserId;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListTile(
          leading: Icon(
            isOwnMessage ? Icons.delete_outline : Icons.flag_outlined,
            color: Colors.redAccent,
          ),
          title: Text(isOwnMessage ? 'Mesajı sil' : 'Kişiyi şikayet et'),
          onTap: () {
            Navigator.pop(sheetContext);
            if (isOwnMessage) {
              unawaited(_deleteOwnMessage(message));
            } else {
              unawaited(_reportParticipant(message));
            }
          },
        ),
      ),
    );
  }

  Future<void> _deleteOwnMessage(
    QueryDocumentSnapshot<Map<String, dynamic>> message,
  ) async {
    if (message.data()['sender_uid']?.toString() != widget.currentUserId) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Mesajı sil?'),
        content: const Text('Bu mesaj sohbetten kaldırılacak.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await message.reference.delete();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Mesaj silindi.')));
      }
    } on FirebaseException catch (error) {
      debugPrint('İlan mesajı silinemedi (${error.code}): ${error.message}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Mesaj silinemedi. Tekrar deneyin.')),
        );
      }
    }
  }

  Future<void> _reportParticipant(
    QueryDocumentSnapshot<Map<String, dynamic>> message,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    final data = message.data();
    final senderUid = data['sender_uid']?.toString() ?? '';
    final text = data['text']?.toString() ?? '';
    if (user == null || senderUid.isEmpty || text.isEmpty) return;
    if (senderUid == user.uid) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Kişiyi şikayet et?'),
        content: const Text(
          'Bu kişinin mesajı ve ilan sohbeti yöneticilere iletilecek.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Şikayet et'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final senderName = data['sender_name']?.toString().trim() ?? '';
    final report = <String, dynamic>{
      'message_type': 'listing',
      'room_id': widget.conversation.id,
      'message_id': message.id,
      'listing_title':
          widget.conversationData['listing_title']?.toString() ?? 'İlan',
      'reported_by': user.uid,
      'sender_id': senderUid,
      'text': text,
      'created_at': FieldValue.serverTimestamp(),
      'status': 'open',
    };
    if (senderName.isNotEmpty) report['sender_name'] = senderName;

    try {
      await FirebaseFirestore.instance
          .collection('chat_message_reports')
          .add(report);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Kişi yöneticilere şikayet edildi.')),
        );
      }
    } catch (error) {
      debugPrint('İlan sohbeti şikayeti gönderilemedi: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Şikayet gönderilemedi. Tekrar deneyin.'),
          ),
        );
      }
    }
  }

  Widget _buildListingMapCard(BuildContext context) {
    final conversationData = widget.conversationData;
    final collection = conversationData['listing_collection']?.toString() ?? '';
    final listingId = conversationData['listing_id']?.toString() ?? '';
    final isProperty = collection == 'property_listings';

    return FutureBuilder<Map<String, dynamic>?>(
      future: _listingDetails,
      builder: (context, snapshot) {
        final listing = snapshot.data ?? const <String, dynamic>{};
        final title =
            listing['title']?.toString() ??
            listing['pet_name']?.toString() ??
            conversationData['listing_title']?.toString() ??
            'İlan bilgisi';
        final photoUrls = listing['photo_urls'];
        final photos = photoUrls is List
            ? photoUrls.whereType<String>().toList()
            : <String>[];
        final firstPhoto = photos.isEmpty ? '' : photos.first;
        final coverImage = listing['cover_image_url']?.toString() ?? '';
        final imageUrl = coverImage.isNotEmpty ? coverImage : firstPhoto;
        final price = listing['price'] ?? conversationData['listing_price'];
        final subtitle = isProperty
            ? price is num
                  ? _formatListingPrice(price)
                  : 'Emlak ilanı'
            : collection == 'pet_adoption_listings'
            ? 'Sahiplendirme ilanı'
            : 'Hayvan ilanı';
        final location = [
          listing['district']?.toString() ?? '',
          listing['city']?.toString() ?? '',
        ].where((part) => part.trim().isNotEmpty).join(', ');

        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF25251F), Color(0xFF17191D)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.16),
                  blurRadius: 18,
                  offset: const Offset(0, 7),
                ),
              ],
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: 70,
                    height: 70,
                    child: imageUrl.isEmpty
                        ? _listingImagePlaceholder(isProperty)
                        : Image.network(
                            imageUrl,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                _listingImagePlaceholder(isProperty),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isProperty ? 'İLAN DETAYI' : 'İLAN BİLGİSİ',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                          fontSize: 10,
                          letterSpacing: 1.1,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        location.isNotEmpty
                            ? '$subtitle · $location'
                            : subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFB8B8B8),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (snapshot.hasError)
                        const Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: Text(
                            'İlan ayrıntıları yüklenemedi.',
                            style: TextStyle(
                              color: Color(0xFFFFB4AB),
                              fontSize: 10,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: listingId.isEmpty
                      ? null
                      : () => unawaited(
                          widget.onOpenListing(collection, listingId),
                        ),
                  icon: const Icon(Icons.map_outlined, size: 17),
                  label: const Text('İlana git'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 10,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _listingImagePlaceholder(bool isProperty) {
    return ColoredBox(
      color: const Color(0xFF30302A),
      child: Icon(
        isProperty ? Icons.home_work_rounded : Icons.pets_rounded,
        color: const Color(0xFFFFB15C),
        size: 30,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.conversationData;
    final messages = widget.conversation
        .collection('messages')
        .orderBy('created_at', descending: true)
        .snapshots();

    return Scaffold(
      appBar: AppBar(
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          data['listing_title']?.toString() ?? 'İlan sohbeti',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: widget.conversation.snapshots(),
        builder: (context, conversationSnapshot) {
          final liveDocument = conversationSnapshot.data;
          final liveData = liveDocument?.data();
          final isClosed =
              data['closed'] == true ||
              (liveDocument != null && !liveDocument.exists) ||
              liveData?['closed'] == true;
          return Column(
            children: [
              _buildListingMapCard(context),
              Expanded(
                child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: messages,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return const Center(
                        child: Text('Mesajlar yüklenemedi. Tekrar deneyin.'),
                      );
                    }
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final documents = snapshot.data?.docs ?? const [];
                    if (documents.isEmpty) {
                      return _ListingChatsMessage(
                        icon: isClosed
                            ? Icons.lock_outline_rounded
                            : Icons.waving_hand_rounded,
                        title: isClosed ? 'Sohbet kapatıldı' : 'Sohbeti başlat',
                        subtitle: isClosed
                            ? 'Diğer hesabın silinmesi nedeniyle yeni mesaj gönderilemez.'
                            : 'İlan hakkında mesajını yazıp gönderebilirsin.',
                      );
                    }
                    return ListView.builder(
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                      itemCount: documents.length,
                      itemBuilder: (context, index) {
                        final messageDocument = documents[index];
                        final message = messageDocument.data();
                        final senderUid =
                            message['sender_uid']?.toString() ?? '';
                        final isMine = senderUid == widget.currentUserId;
                        final storedSenderName =
                            message['sender_name']?.toString().trim() ?? '';
                        final senderName = isMine
                            ? _displayName.isEmpty
                                  ? 'Ad belirtilmemiş'
                                  : _displayName
                            : storedSenderName.isNotEmpty &&
                                  storedSenderName != 'Kullanıcı' &&
                                  storedSenderName != 'Ad belirtilmemiş'
                            ? storedSenderName
                            : _otherParticipantName.isNotEmpty
                            ? _otherParticipantName
                            : 'Yükleniyor…';
                        return Align(
                          alignment: isMine
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: GestureDetector(
                            onLongPress: () =>
                                _showMessageActions(messageDocument),
                            child: Container(
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.sizeOf(context).width * 0.78,
                              ),
                              margin: const EdgeInsets.only(bottom: 9),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: isMine
                                    ? const Color(0xFF713B1D)
                                    : Theme.of(context)
                                          .colorScheme
                                          .surfaceContainer,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      CircleAvatar(
                                        radius: 10,
                                        backgroundColor: isMine
                                            ? Colors.white.withValues(
                                                alpha: 0.18,
                                              )
                                            : Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                                  .withValues(alpha: 0.18),
                                        child: Text(
                                          senderName.isEmpty
                                              ? '?'
                                              : senderName
                                                    .trim()
                                                    .substring(0, 1)
                                                    .toUpperCase(),
                                          style: TextStyle(
                                            color: isMine
                                                ? Colors.white
                                                : Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 7),
                                      Flexible(
                                        child: Text(
                                          senderName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: isMine
                                                ? Colors.white
                                                : Theme.of(context)
                                                      .colorScheme
                                                      .primary,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 7),
                                  Text(
                                    message['text']?.toString() ?? '',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              if (isClosed)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                    child: Row(
                      children: [
                        const Icon(Icons.lock_outline_rounded, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Diğer hesabın silinmesi nedeniyle bu sohbet kapatıldı.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _messageController,
                            minLines: 1,
                            maxLines: 5,
                            maxLength: 2000,
                            textCapitalization: TextCapitalization.sentences,
                            decoration: const InputDecoration(
                              hintText: 'Mesaj yaz...',
                              counterText: '',
                            ),
                            onSubmitted: (_) => _sendMessage(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          style: IconButton.styleFrom(
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _isSending ? null : _sendMessage,
                          icon: _isSending
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.send_rounded),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _ListingChatsMessage extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _ListingChatsMessage({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
