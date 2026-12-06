import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart' as drag;
import 'package:yeomai_sync/model/device_presence.dart';
import 'package:yeomai_sync/model/direct_transfer.dart';
import 'package:yeomai_sync/model/message.dart';
import 'package:yeomai_sync/platform/external_links.dart';
import 'package:yeomai_sync/platform/native_paste.dart';
import 'package:yeomai_sync/platform/windows_file_drop.dart';
import 'package:yeomai_sync/sync/sync_controller.dart';
import 'package:yeomai_sync/ui/theme.dart';
import 'package:yeomai_sync/ui/ui_helpers.dart';
import 'package:yeomai_sync/ui/widgets/home_header.dart';
import 'package:yeomai_sync/ui/widgets/lan_targets_bar.dart';
import 'package:yeomai_sync/ui/widgets/message_card.dart';
import 'package:yeomai_sync/ui/widgets/composer.dart';

void main() {
  test('pasted text replaces the current selection', () {
    final value = insertTextAtSelection(
      const TextEditingValue(
        text: 'hello world',
        selection: TextSelection(baseOffset: 6, extentOffset: 11),
      ),
      'paste',
    );

    expect(value.text, 'hello paste');
    expect(value.selection, const TextSelection.collapsed(offset: 11));
  });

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
    await tester.tap(find.text('关于 1.0.5+5'));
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

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('取消收藏'), findsOneWidget);
    expect(find.text('复制'), findsNothing);
    expect(find.text('全选'), findsNothing);
  });

  testWidgets('LAN target bar supports selecting multiple devices', (
    tester,
  ) async {
    final selected = <String>{};
    final devices = [
      const DevicePresence(
        id: 'mac',
        name: '家Mac',
        platform: 'macos',
        online: true,
        current: false,
        lastSeenAt: null,
        publicKey: 'key',
        keyGeneration: 1,
        localNetwork: LocalNetworkState.available,
        host: '192.0.2.1',
        port: 47821,
      ),
      const DevicePresence(
        id: 'phone',
        name: '苹果手机',
        platform: 'ios',
        online: true,
        current: false,
        lastSeenAt: null,
        publicKey: 'key',
        keyGeneration: 1,
        localNetwork: LocalNetworkState.available,
        host: '192.0.2.2',
        port: 47821,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => LanTargetsBar(
              devices: devices,
              selectedIds: selected,
              onSelected: (id) {
                setState(() {
                  if (!selected.add(id)) selected.remove(id);
                });
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('家Mac'));
    await tester.tap(find.text('苹果手机'));
    await tester.pumpAndSettle();

    expect(selected, {'mac', 'phone'});
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
  });

  testWidgets('attachment action remains visible on a narrow mobile width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var opened = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageCard(
            message: Message(
              id: 'attachment-message',
              seq: 1,
              text: '',
              attachments: const [
                Attachment(
                  id: 'file',
                  name: 'document.pdf',
                  mime: 'application/pdf',
                  size: 1024,
                ),
              ],
              createdAt: DateTime.utc(2026),
            ),
            onOpenAttachment: (_) => opened += 1,
            onPreviewImage: (_) async => Uint8List(0),
            onDelete: () {},
            imageUrl: (_) => '',
            imageHeaders: const {},
            downloadProgressFor: (_) => null,
            isDownloaded: (_) => false,
          ),
        ),
      ),
    );

    expect(find.byTooltip('下载原文件'), findsOneWidget);
    await tester.tap(find.byTooltip('下载原文件'));
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('received direct attachment exposes a view action', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var opened = 0;
    const file = DirectTransferFile(
      id: 'direct-file',
      name: 'photo.png',
      mime: 'image/png',
      size: 1024,
      sha256:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    final timestamp = DateTime.utc(2026);
    final directTransfer = DirectTransfer(
      transferId: 'transfer',
      status: DirectTransferStatus.completed,
      sender: const DirectTransferDevice(
        id: 'mac',
        name: '家Mac',
        platform: 'macos',
      ),
      recipient: const DirectTransferDevice(
        id: 'phone',
        name: '苹果手机',
        platform: 'ios',
      ),
      text: '',
      files: const [file],
      createdAt: timestamp,
      updatedAt: timestamp,
      completedAt: timestamp,
      errorCode: null,
      errorMessage: null,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageCard(
            message: Message(
              id: 'direct-message',
              seq: 1,
              text: '',
              attachments: const [],
              kind: MessageKind.lanTransfer,
              directTransfer: directTransfer,
              createdAt: timestamp,
            ),
            onOpenAttachment: (_) {},
            onPreviewImage: (_) async => Uint8List(0),
            onDelete: () {},
            imageUrl: (_) => '',
            imageHeaders: const {},
            downloadProgressFor: (_) => null,
            isDownloaded: (_) => false,
            onOpenDirectFile: (_) => opened += 1,
            directFilePath: (_) => '/tmp/photo.png',
            onPreviewDirectFile: (_) async => Uint8List(0),
          ),
        ),
      ),
    );

    expect(find.byTooltip('查看文件'), findsOneWidget);
    expect(find.text('家Mac'), findsOneWidget);
    expect(find.text('苹果手机'), findsOneWidget);
    expect(find.text('发'), findsOneWidget);
    expect(find.text('收'), findsOneWidget);
    await tester.tap(find.byTooltip('查看文件'));
    expect(opened, 1);
  });

  testWidgets('direct message actions stay aligned to the right edge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final timestamp = DateTime.utc(2026);
    final directTransfer = DirectTransfer(
      transferId: 'transfer',
      status: DirectTransferStatus.completed,
      sender: const DirectTransferDevice(
        id: 'mac',
        name: '家Mac',
        platform: 'macos',
      ),
      recipient: const DirectTransferDevice(
        id: 'phone',
        name: '苹果手机',
        platform: 'ios',
      ),
      text: '123',
      files: const [],
      createdAt: timestamp,
      updatedAt: timestamp,
      completedAt: timestamp,
      errorCode: null,
      errorMessage: null,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MessageCard(
                message: Message(
                  id: 'direct-message',
                  seq: 1,
                  text: '',
                  attachments: const [],
                  kind: MessageKind.lanTransfer,
                  directTransfer: directTransfer,
                  createdAt: timestamp,
                ),
                onOpenAttachment: (_) {},
                onPreviewImage: (_) async => Uint8List(0),
                onDelete: () {},
                imageUrl: (_) => '',
                imageHeaders: const {},
                downloadProgressFor: (_) => null,
                isDownloaded: (_) => false,
              ),
              MessageCard(
                message: Message(
                  id: 'shared-message',
                  seq: 2,
                  text: '456',
                  attachments: const [],
                  createdAt: timestamp,
                ),
                onOpenAttachment: (_) {},
                onPreviewImage: (_) async => Uint8List(0),
                onDelete: () {},
                imageUrl: (_) => '',
                imageHeaders: const {},
                downloadProgressFor: (_) => null,
                isDownloaded: (_) => false,
              ),
            ],
          ),
        ),
      ),
    );

    final deleteButtons = find.byTooltip('删除记录');
    expect(deleteButtons, findsNWidgets(2));
    final directDeleteCenter = tester.getCenter(deleteButtons.at(0));
    final sharedDeleteCenter = tester.getCenter(deleteButtons.at(1));
    expect(find.text('苹果手机'), findsOneWidget);
    expect(find.text('收'), findsOneWidget);
    expect(directDeleteCenter.dx, greaterThan(270));
    expect((directDeleteCenter.dx - sharedDeleteCenter.dx).abs(), lessThan(1));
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
            sending: false,
            online: true,
            onPickFiles: () {},
            onPaste: () async {},
            onDropFiles: (_) {},
            onDropText: (_) {},
            onDropError: (_) {},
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

  testWidgets('composer overrides the standard paste action', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    var pastes = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageComposer(
            controller: controller,
            focusNode: focusNode,
            files: const [],
            picking: false,
            sending: false,
            online: true,
            onPickFiles: () {},
            onPaste: () async => pastes += 1,
            onDropFiles: (_) {},
            onDropText: (_) {},
            onDropError: (_) {},
            onRemoveFile: (_) {},
            onSend: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();

    expect(pastes, 1);
    expect(controller.text, isEmpty);
  });

  testWidgets('desktop composer installs the native drop region', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageComposer(
            controller: controller,
            focusNode: focusNode,
            files: const [],
            picking: false,
            sending: false,
            online: true,
            onPickFiles: () {},
            onPaste: () async {},
            onDropFiles: (_) {},
            onDropText: (_) {},
            onDropError: (_) {},
            onRemoveFile: (_) {},
            onSend: () {},
          ),
        ),
      ),
    );

    expect(find.byType(drag.DropRegion), findsOneWidget);
  });

  testWidgets('Windows native file drop forwards paths', (tester) async {
    final received = <String>[];
    WindowsFileDrop.listen((paths) async => received.addAll(paths));
    addTearDown(() => WindowsFileDrop.listen(null));

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'site.yeomai.yeomaiSync/windows_file_drop',
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('filesDropped', [
              r'C:\Users\test\one.txt',
              r'C:\Users\test\two.txt',
            ]),
          ),
          (_) {},
        );

    expect(received, [r'C:\Users\test\one.txt', r'C:\Users\test\two.txt']);
  });

  testWidgets('native paste shortcut invokes the clipboard handler', (
    tester,
  ) async {
    var pastes = 0;
    NativePaste.listen(() async => pastes += 1);
    addTearDown(() => NativePaste.listen(null));

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'site.yeomai.yeomaiSync/native_paste',
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('paste'),
          ),
          (_) {},
        );

    expect(pastes, 1);
  });
}
