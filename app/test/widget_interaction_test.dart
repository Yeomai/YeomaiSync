import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yeomai_sync/model/message.dart';
import 'package:yeomai_sync/platform/external_links.dart';
import 'package:yeomai_sync/sync/sync_controller.dart';
import 'package:yeomai_sync/ui/theme.dart';
import 'package:yeomai_sync/ui/widgets/home_header.dart';
import 'package:yeomai_sync/ui/widgets/message_card.dart';
import 'package:yeomai_sync/ui/widgets/composer.dart';

void main() {
  test('release page targets the public GitHub releases', () {
    expect(
      releasePageUri.toString(),
      'https://github.com/Yeomai/YeomaiSync/releases',
    );
  });

  testWidgets('about menu invokes its action', (tester) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeHeader(
            username: 'owner',
            connection: ConnectionStatus.online,
            onLogout: () {},
            onEditAccount: () {},
            themeMode: ThemeMode.light,
            onThemeChanged: (_) {},
            palette: AppPalette.blue,
            onPaletteChanged: (_) {},
            startupSupported: false,
            startupEnabled: false,
            onToggleStartup: () {},
            onShowLoginDevices: () {},
            onClearAllMessages: () {},
            onRefresh: () {},
            onSearch: () {},
            onAbout: () => opened = true,
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关于 1.0.4+4'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
  });

  testWidgets('message card text is directly selectable', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageCard(
            message: Message(
              id: 'message',
              seq: 1,
              text: '可直接选中的文字',
              attachments: const [],
              createdAt: DateTime.utc(2026),
            ),
            onOpenAttachment: (_) {},
            onPreviewImage: (_) async => Uint8List(0),
            onDelete: () {},
            imageUrl: (_) => '',
            imageHeaders: const {},
            downloadProgressFor: (_) => null,
            isDownloaded: (_) => false,
            isFavorite: true,
            onFavorite: () async {},
          ),
        ),
      ),
    );

    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.text('可直接选中的文字'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    expect(find.byKey(const ValueKey('favorite-card-glow')), findsOneWidget);

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('可直接选中的文字')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('取消收藏'), findsOneWidget);
    expect(find.text('复制'), findsNothing);
    expect(find.text('全选'), findsNothing);
  });

  testWidgets('enter sends while shift enter inserts a newline', (
    tester,
  ) async {
    final controller = TextEditingController(text: '第一行');
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    var sends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageComposer(
            controller: controller,
            focusNode: focusNode,
            files: const [],
            picking: false,
            online: true,
            onPickFiles: () {},
            onRemoveFile: (_) {},
            onSend: () => sends++,
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(sends, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(controller.text, '第一行\n');
    expect(sends, 1);
  });
}
