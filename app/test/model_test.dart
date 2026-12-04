import 'package:flutter_test/flutter_test.dart';
import 'package:yeomai_sync/model/favorites.dart';
import 'package:yeomai_sync/model/message.dart';
import 'package:yeomai_sync/model/pending_message.dart';
import 'package:yeomai_sync/sync/sync_state.dart';

void main() {
  test('parses a message with multiple attachments', () {
    final message = Message.fromJson({
      'id': '0198d94c-2000-7000-8000-000000000001',
      'seq': 12,
      'text': '同步内容',
      'createdAt': '2026-11-28T02:00:00.000Z',
      'attachments': [
        {
          'id': '0198d94c-2000-7000-8000-000000000002',
          'name': 'photo.heic',
          'mime': 'image/heic',
          'size': 123,
        },
        {
          'id': '0198d94c-2000-7000-8000-000000000003',
          'name': 'clip.mp4',
          'mime': 'video/mp4',
          'size': 456,
        },
      ],
    });

    expect(message.seq, 12);
    expect(message.attachments, hasLength(2));
    expect(message.attachments.last.name, 'clip.mp4');
  });

  test('parses direct transfer metadata without server attachments', () {
    final message = Message.fromJson({
      'id': '0198d94c-2000-7000-8000-000000000020',
      'seq': 20,
      'text': '局域网直传',
      'kind': 'lan_transfer',
      'createdAt': '2026-12-05T02:00:00.000Z',
      'attachments': <Object>[],
      'directTransfer': {
        'transferId': '0198d94c-2000-7000-8000-000000000020',
        'status': 'completed',
        'sender': {
          'id': '0198d94c-2000-7000-8000-000000000021',
          'name': 'Mac',
          'platform': 'macos',
        },
        'recipient': {
          'id': '0198d94c-2000-7000-8000-000000000022',
          'name': 'Phone',
          'platform': 'ios',
        },
        'files': [
          {
            'id': '0198d94c-2000-7000-8000-000000000023',
            'name': 'report.pdf',
            'mime': 'application/pdf',
            'size': 42,
            'sha256': List.filled(64, 'a').join(),
          },
        ],
        'createdAt': '2026-12-05T02:00:00.000Z',
        'updatedAt': '2026-12-05T02:01:00.000Z',
        'completedAt': '2026-12-05T02:01:00.000Z',
        'errorCode': null,
        'errorMessage': null,
      },
    });

    expect(message.isDirectTransfer, isTrue);
    expect(message.attachments, isEmpty);
    expect(message.directTransfer?.files.single.name, 'report.pdf');
    expect(message.directTransfer?.status.name, 'completed');
  });

  test('parses a paged search response', () {
    final page = MessagePage.fromJson({
      'items': [
        {
          'id': '0198d94c-2000-7000-8000-000000000001',
          'seq': 12,
          'text': '季度总结',
          'createdAt': '2026-11-28T02:00:00.000Z',
          'attachments': <Object>[],
        },
      ],
      'hasMore': true,
    });

    expect(page.items.single.text, '季度总结');
    expect(page.hasMore, isTrue);
  });

  test('parses favorite folders and nested paths', () {
    final snapshot = FavoritesSnapshot.fromJson({
      'folders': [
        {
          'id': '0198d94c-2000-7000-8000-000000000010',
          'name': '工作',
          'parentId': null,
          'createdAt': '2026-12-03T02:00:00.000Z',
        },
        {
          'id': '0198d94c-2000-7000-8000-000000000011',
          'name': '灵感',
          'parentId': '0198d94c-2000-7000-8000-000000000010',
          'createdAt': '2026-12-03T02:01:00.000Z',
        },
      ],
      'items': [
        {
          'folderId': '0198d94c-2000-7000-8000-000000000011',
          'createdAt': '2026-12-03T02:02:00.000Z',
          'message': {
            'id': '0198d94c-2000-7000-8000-000000000001',
            'seq': 12,
            'text': '收藏内容',
            'createdAt': '2026-12-03T02:00:00.000Z',
            'attachments': <Object>[],
          },
        },
      ],
    });

    expect(snapshot.folders, hasLength(2));
    expect(snapshot.items.single.folderId, snapshot.folders.last.id);
    final state = SyncState(favorites: snapshot.items);
    expect(state.isMessageFavorite(snapshot.items.single.message.id), isTrue);
  });

  test('sums total queued attachment size', () {
    final message = PendingMessage(
      id: 'message',
      text: '',
      createdAt: DateTime.utc(2026),
      attachments: const [
        PendingAttachment(
          id: 'one',
          name: 'one.png',
          mime: 'image/png',
          size: 10,
        ),
        PendingAttachment(
          id: 'two',
          name: 'two.mp4',
          mime: 'video/mp4',
          size: 20,
        ),
      ],
    );

    expect(message.totalSize, 30);
  });

  test('marks a pending message exhausted after three failures', () {
    final message = PendingMessage(
      id: 'message',
      text: '',
      createdAt: DateTime.utc(2026),
      attachments: const [],
    );

    expect(message.retryExhausted, isFalse);
    expect(message.copyWith(failureCount: 2).retryExhausted, isFalse);
    expect(message.copyWith(failureCount: 3).retryExhausted, isTrue);
    expect(
      skippedZeroByteMessage(['empty.txt', 'empty.db']),
      '已跳过 2 个 0 KB 文件：empty.txt、empty.db',
    );
  });

  test('limits the total queued message count and bytes', () {
    final message = PendingMessage(
      id: 'message',
      text: '',
      createdAt: DateTime.utc(2026),
      attachments: const [],
    );

    expect(
      pendingQueueLimitError(List.filled(maxPendingQueueMessages, message), 1),
      contains('$maxPendingQueueMessages 条'),
    );
    expect(
      pendingQueueLimitError([message], maxPendingQueueBytes + 1),
      contains('200 MB'),
    );
  });
}
