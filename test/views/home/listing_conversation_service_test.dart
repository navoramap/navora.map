import 'package:flutter_test/flutter_test.dart';
import 'package:navora_map/views/home/listing_chats_page.dart';

void main() {
  test('conversation ID is independent of participant order', () {
    final first = ListingConversationService.conversationId(
      listingCollection: 'property_listings',
      listingId: 'listing-1',
      ownerUid: 'owner',
      contactUid: 'visitor',
    );
    final reversed = ListingConversationService.conversationId(
      listingCollection: 'property_listings',
      listingId: 'listing-1',
      ownerUid: 'visitor',
      contactUid: 'owner',
    );

    expect(first, reversed);
  });

  test('different listings have separate conversation IDs', () {
    final first = ListingConversationService.conversationId(
      listingCollection: 'property_listings',
      listingId: 'listing-1',
      ownerUid: 'owner',
      contactUid: 'visitor',
    );
    final second = ListingConversationService.conversationId(
      listingCollection: 'property_listings',
      listingId: 'listing-2',
      ownerUid: 'owner',
      contactUid: 'visitor',
    );

    expect(first, isNot(second));
  });
}
