import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/chat_model.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/message_model.dart';
import 'package:touchfish_client/models/message_panel_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/screens/chat_detail/widgets/message_list_view.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/feature_flags.dart';
import 'package:touchfish_client/theme/layout_style_mapper.dart';
import 'package:touchfish_client/widgets/chat_input_bar.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/chat_detail_blocks.dart';
import 'package:touchfish_client/widgets/layout/slot_renderer.dart';
import 'package:touchfish_client/widgets/mention_text_field.dart';
import 'package:touchfish_client/widgets/message_bubble.dart';

Widget _harness(
  Widget child, {
  Size size = const Size(1024, 768),
  bool highContrast = false,
}) {
  return ProviderScope(
    child: MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(size: size, highContrast: highContrast),
        child: Scaffold(body: child),
      ),
    ),
  );
}

ChatMessage _msg({
  required int id,
  required String text,
  bool isMe = false,
  int senderUid = 2,
  String? senderName = 'Alice',
  DateTime? timestamp,
  MessageType type = MessageType.text,
  MessageMedia? media,
}) {
  return ChatMessage(
    id: 'm-$id',
    mid: id,
    clientMid: 'c-$id',
    senderUid: isMe ? 1 : senderUid,
    senderName: isMe ? 'Me' : senderName,
    text: text,
    timestamp: timestamp ?? DateTime(2026, 5, 1, 10, 0),
    isMe: isMe,
    status: MessageStatus.sent,
    type: type,
    media: media,
  );
}

ChatRoom _room({ChatType type = ChatType.group}) => ChatRoom(
  id: type == ChatType.group ? 'G100' : 'U2',
  name: type == ChatType.group ? 'Dev Group' : 'Alice',
  type: type,
);

BorderRadius? _bubbleRadiusFor(WidgetTester tester, String text) {
  final textFinder = find.text(text);
  final containerFinder = find.ancestor(
    of: textFinder,
    matching: find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).borderRadius is BorderRadius,
    ),
  );
  final container = tester.widget<Container>(containerFinder.first);
  return (container.decoration as BoxDecoration).borderRadius as BorderRadius;
}

BoxDecoration _bubbleDecorationFor(WidgetTester tester, String text) {
  final textFinder = find.text(text);
  final containerFinder = find.ancestor(
    of: textFinder,
    matching: find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).borderRadius is BorderRadius,
    ),
  );
  final container = tester.widget<Container>(containerFinder.first);
  return container.decoration as BoxDecoration;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    FeatureFlags.instance.resetForTest();
    TfLayoutBlockRegistry.resetForTest();
  });

  group('TfMessagePanelConfig', () {
    test('parses valid params and enforces value equality with toolbar', () {
      const block = TfLayoutBlock(
        id: 'mp-1',
        type: 'message_panel',
        variant: 'cards',
        params: {
          'bubble': {
            'shape': 'pill',
            'tail': false,
            'self_style': 'self-card',
            'other_style': 'other-card',
          },
          'density': 'comfortable',
          'show_avatars': 'always',
          'show_names': false,
          'time_divider': 'always',
          'composer': {
            'style': 'comp-1',
            'toolbar': ['emoji', 'image'],
            'send_button': 'text',
          },
        },
      );

      final a = TfMessagePanelConfig.fromBlock(block);
      final b = TfMessagePanelConfig.fromBlock(block);
      final c = a.copyWith(composerToolbar: ['image', 'emoji']);

      expect(a.variant, 'cards');
      expect(a.bubbleShape, 'pill');
      expect(a.bubbleTail, isFalse);
      expect(a.selfStyleId, 'self-card');
      expect(a.otherStyleId, 'other-card');
      expect(a.density, 'comfortable');
      expect(a.showAvatars, 'always');
      expect(a.showNames, isFalse);
      expect(a.timeDivider, 'always');
      expect(a.composerStyleId, 'comp-1');
      expect(a.composerToolbar, ['emoji', 'image']);
      expect(a.sendButton, 'text');
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == c, isFalse);
    });

    test('falls back leniently on invalid fields and preserves empty toolbar', () {
      const block = TfLayoutBlock(
        id: 'mp-2',
        type: 'message_panel',
        variant: 'unknown',
        params: {
          'bubble': {'shape': 'triangle', 'tail': 'nope'},
          'density': 'huge',
          'show_avatars': 'sometimes',
          'show_names': 123,
          'time_divider': 'often',
          'composer': {
            'toolbar': [],
            'send_button': 'floating',
          },
        },
      );

      final cfg = TfMessagePanelConfig.fromBlock(block);
      expect(cfg.variant, 'bubbles');
      expect(cfg.bubbleShape, 'rounded');
      expect(cfg.bubbleTail, isTrue);
      expect(cfg.density, 'normal');
      expect(cfg.showAvatars, 'group_only');
      expect(cfg.showNames, isTrue);
      expect(cfg.timeDivider, 'auto');
      expect(cfg.composerToolbar, isEmpty);
      expect(cfg.sendButton, 'icon');
    });
  });

  group('MessageBubble variants', () {
    const customStyles = [
      TfCardStyle(
        id: 'self-s',
        bg: '#112233',
        opacity: 80,
        border: TfLayoutBorder(color: '#FF0000', width: 2, opacity: 100),
        shadow: TfCardShadow.soft,
      ),
      TfCardStyle(
        id: 'other-s',
        bg: '#445566',
        opacity: 70,
        border: TfLayoutBorder(color: '#00FF00', width: 1, opacity: 100),
        shadow: TfCardShadow.lifted,
      ),
    ];

    testWidgets('bubbles maps rounded, square, pill shapes and tail corners', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          Column(
            children: [
              MessageBubble(
                message: _msg(id: 1, text: 'self-rounded', isMe: true),
                panelConfig: const TfMessagePanelConfig(
                  variant: 'bubbles',
                  bubbleShape: 'rounded',
                  bubbleTail: true,
                ),
              ),
              MessageBubble(
                message: _msg(id: 2, text: 'other-pill', isMe: false),
                panelConfig: const TfMessagePanelConfig(
                  variant: 'bubbles',
                  bubbleShape: 'pill',
                  bubbleTail: true,
                ),
              ),
              MessageBubble(
                message: _msg(id: 3, text: 'self-square-notail', isMe: true),
                panelConfig: const TfMessagePanelConfig(
                  variant: 'bubbles',
                  bubbleShape: 'square',
                  bubbleTail: false,
                ),
              ),
            ],
          ),
        ),
      );

      final r1 = _bubbleRadiusFor(tester, 'self-rounded')!;
      expect(r1.topLeft, const Radius.circular(14));
      expect(r1.bottomRight, const Radius.circular(4));

      final r2 = _bubbleRadiusFor(tester, 'other-pill')!;
      expect(r2.topRight, const Radius.circular(22));
      expect(r2.bottomLeft, const Radius.circular(6));

      final r3 = _bubbleRadiusFor(tester, 'self-square-notail')!;
      expect(r3.topLeft, const Radius.circular(4));
      expect(r3.bottomRight, const Radius.circular(4));
    });

    testWidgets('bubbles applies self/other style and high-contrast opacity', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          Column(
            children: [
              MessageBubble(
                message: _msg(id: 10, text: 'styled-self', isMe: true),
                panelConfig: const TfMessagePanelConfig(
                  selfStyleId: 'self-s',
                  otherStyleId: 'other-s',
                ),
                layoutStyles: customStyles,
              ),
              MessageBubble(
                message: _msg(id: 11, text: 'styled-other', isMe: false),
                panelConfig: const TfMessagePanelConfig(
                  selfStyleId: 'self-s',
                  otherStyleId: 'other-s',
                ),
                layoutStyles: customStyles,
              ),
            ],
          ),
          highContrast: true,
        ),
      );

      final selfDeco = _bubbleDecorationFor(tester, 'styled-self');
      final otherDeco = _bubbleDecorationFor(tester, 'styled-other');
      expect(selfDeco.color!.a, closeTo(1.0, 0.001));
      expect(otherDeco.color!.a, closeTo(1.0, 0.001));
      expect(selfDeco.border, isNotNull);
      expect(otherDeco.border, isNotNull);
      expect(selfDeco.boxShadow, isNotEmpty);
      expect(otherDeco.boxShadow, isNotEmpty);
    });

    testWidgets('bubbles respects showNames and density padding', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          Column(
            children: [
              MessageBubble(
                message: _msg(id: 20, text: 'compact-msg', isMe: false),
                showAvatar: true,
                panelConfig: const TfMessagePanelConfig(
                  density: 'compact',
                  showNames: false,
                ),
              ),
              MessageBubble(
                message: _msg(id: 21, text: 'comfy-msg', isMe: false),
                showAvatar: true,
                panelConfig: const TfMessagePanelConfig(
                  density: 'comfortable',
                  showNames: true,
                ),
              ),
            ],
          ),
        ),
      );

      // Sender name 'Alice' should appear only once (for comfy-msg).
      expect(find.text('Alice'), findsOneWidget);

      final compactContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('compact-msg'),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.padding is EdgeInsets,
          ),
        ).first,
      );
      final comfyContainer = tester.widget<Container>(
        find.ancestor(
          of: find.text('comfy-msg'),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.padding is EdgeInsets,
          ),
        ).first,
      );
      expect(
        (compactContainer.padding as EdgeInsets).horizontal,
        lessThan((comfyContainer.padding as EdgeInsets).horizontal),
      );
    });

    testWidgets('flat collapses avatar and sender name on follow-up message', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          Column(
            children: [
              MessageBubble(
                message: _msg(id: 30, text: 'flat-first', senderName: 'Bob'),
                showAvatar: true,
                isGroupChat: true,
                panelConfig: const TfMessagePanelConfig(
                  variant: 'flat',
                  showAvatars: 'always',
                ),
              ),
              MessageBubble(
                message: _msg(id: 31, text: 'flat-second', senderName: 'Bob'),
                showAvatar: false,
                isGroupChat: true,
                panelConfig: const TfMessagePanelConfig(
                  variant: 'flat',
                  showAvatars: 'always',
                ),
              ),
            ],
          ),
        ),
      );

      expect(find.text('Bob'), findsOneWidget);
      expect(find.byType(CircleAvatar), findsOneWidget);
    });

    testWidgets('cards renders header, body, receipt footer, and style', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          MessageBubble(
            message: _msg(id: 40, text: 'card-body', isMe: true),
            showAvatar: true,
            isGroupChat: true,
            readReceiptLabel: 'Read',
            panelConfig: const TfMessagePanelConfig(
              variant: 'cards',
              selfStyleId: 'self-s',
              showAvatars: 'always',
            ),
            layoutStyles: customStyles,
          ),
        ),
      );

      expect(find.text('card-body'), findsOneWidget);
      expect(find.text('Read'), findsOneWidget);
      expect(find.text('Me'), findsOneWidget);
      final deco = _bubbleDecorationFor(tester, 'card-body');
      expect(deco.border, isNotNull);
      expect(deco.boxShadow, isNotEmpty);
    });
  });

  group('MessageListView panelConfig', () {
    Widget buildList({
      required List<ChatMessage> messages,
      required ChatRoom room,
      required TfMessagePanelConfig panelConfig,
      ScrollController? controller,
    }) {
      return _harness(
        MessageListView(
          messages: messages,
          scrollController: controller ?? ScrollController(),
          galleryItems: const [],
          imageIndexById: const {},
          essenceMids: const [],
          pinnedMessages: const [],
          essenceEnabled: false,
          currentRoom: room,
          canModerateGroup: false,
          onRefresh: () {},
          onReply: (_) {},
          onForward: (_) {},
          onRecall: (_) {},
          onQuoteTap: (_) {},
          onPinToggle: (_) {},
          onEssenceToggle: (_) {},
          canRecall: (_) => false,
          canDeleteLocally: (_) => false,
          noMessagesText: 'empty',
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
          panelConfig: panelConfig,
        ),
      );
    }

    testWidgets('show_avatars modes and time_divider auto/always/never', (
      tester,
    ) async {
      final base = DateTime(2026, 5, 1, 10, 0);
      final msgs = [
        _msg(id: 1, text: 'm1', timestamp: base),
        _msg(id: 2, text: 'm2', timestamp: base.add(const Duration(minutes: 1))),
        _msg(id: 3, text: 'm3', timestamp: base.add(const Duration(minutes: 10))),
      ];

      // auto time dividers: m1 (first) and m3 (gap >= 5m) -> 2 dividers
      final k1 = chatMessageStableKey(msgs[0]);
      final k2 = chatMessageStableKey(msgs[1]);
      final k3 = chatMessageStableKey(msgs[2]);
      await tester.pumpWidget(
        buildList(
          messages: msgs,
          room: _room(type: ChatType.direct),
          panelConfig: const TfMessagePanelConfig(
            showAvatars: 'group_only',
            timeDivider: 'auto',
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(ValueKey('message-time-divider-$k1')), findsOneWidget);
      expect(find.byKey(ValueKey('message-time-divider-$k2')), findsNothing);
      expect(find.byKey(ValueKey('message-time-divider-$k3')), findsOneWidget);
      // group_only in direct chat hides avatars
      expect(find.byType(CircleAvatar), findsNothing);

      // always time dividers -> 3 dividers; always avatars -> 3 avatars (bubbles)
      await tester.pumpWidget(
        buildList(
          messages: msgs,
          room: _room(type: ChatType.direct),
          panelConfig: const TfMessagePanelConfig(
            showAvatars: 'always',
            timeDivider: 'always',
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(ValueKey('message-time-divider-$k1')), findsOneWidget);
      expect(find.byKey(ValueKey('message-time-divider-$k2')), findsOneWidget);
      expect(find.byKey(ValueKey('message-time-divider-$k3')), findsOneWidget);
      expect(find.byType(CircleAvatar), findsNWidgets(3));

      // never -> 0 dividers, 0 avatars
      await tester.pumpWidget(
        buildList(
          messages: msgs,
          room: _room(type: ChatType.group),
          panelConfig: const TfMessagePanelConfig(
            showAvatars: 'never',
            timeDivider: 'never',
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(ValueKey('message-time-divider-$k1')), findsNothing);
      expect(find.byKey(ValueKey('message-time-divider-$k2')), findsNothing);
      expect(find.byKey(ValueKey('message-time-divider-$k3')), findsNothing);
      expect(find.byType(CircleAvatar), findsNothing);
    });

    testWidgets('virtualizes 10,000 messages without building message #5000', (
      tester,
    ) async {
      final base = DateTime(2026, 1, 1, 0, 0);
      final messages = List<ChatMessage>.generate(
        10000,
        (i) => _msg(
          id: i,
          text: 'bulk-msg-$i',
          isMe: i.isEven,
          senderUid: (i % 5) + 2,
          timestamp: base.add(Duration(seconds: i * 10)),
        ),
      );
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        buildList(
          messages: messages,
          room: _room(type: ChatType.group),
          controller: controller,
          panelConfig: const TfMessagePanelConfig(
            variant: 'bubbles',
            timeDivider: 'auto',
          ),
        ),
      );
      await tester.pump();

      // Tail message is visible (reverse list), middle #5000 must NOT be built.
      final tailKey = chatMessageStableKey(messages[9999]);
      final midKey = chatMessageStableKey(messages[5000]);
      expect(find.byKey(ValueKey('bubble-$tailKey')), findsOneWidget);
      expect(find.byKey(ValueKey('bubble-$midKey')), findsNothing);

      // Scroll slightly and verify virtualization still holds.
      controller.jumpTo(1200);
      await tester.pump();
      expect(find.byKey(ValueKey('bubble-$midKey')), findsNothing);
    });
  });

  group('ChatInputBar customization', () {
    testWidgets('filters toolbar and intersects emoji with FeatureFlags', (
      tester,
    ) async {
      await FeatureFlags.instance.apply(const TfFeatureFlags(sticker: false));
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          ChatInputBar(
            roomId: 'G1',
            controller: controller,
            onSend: () {},
            mentionUsers: const [MentionUser(id: '2', username: 'Alice')],
            panelConfig: const TfMessagePanelConfig(
              composerToolbar: ['emoji'],
              composerStyleId: 'comp-style',
            ),
            layoutStyles: const [
              TfCardStyle(id: 'comp-style', bg: '#223344', opacity: 90, radius: 12),
            ],
          ),
        ),
      );

      // No file/image in toolbar -> attachment icon hidden.
      expect(find.byIcon(Symbols.attach_file), findsNothing);
      // No mention in toolbar -> MentionTextField receives empty list.
      final mentionField = tester.widget<MentionTextField>(
        find.byType(MentionTextField),
      );
      expect(mentionField.mentionUsers, isEmpty);
      // Composer style wraps content in TfLayoutSurface.
      expect(find.byType(TfLayoutSurface), findsOneWidget);

      // Expand tabs -> FeatureFlags.sticker == false hides Emoji tab even though
      // toolbar requested 'emoji'.
      await tester.tap(find.byIcon(Symbols.add));
      await tester.pumpAndSettle();
      expect(find.text('Emoji'), findsNothing);
      expect(find.text('Files'), findsNothing);
      expect(find.text('Special'), findsOneWidget);
    });

    testWidgets('send_button hidden keeps button on mobile width 390, hides on 1024', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'hi');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          ChatInputBar(
            roomId: 'G1',
            controller: controller,
            onSend: () {},
            panelConfig: const TfMessagePanelConfig(sendButton: 'hidden'),
          ),
          size: const Size(390, 844),
        ),
      );
      expect(find.byIcon(Icons.send), findsOneWidget);

      await tester.pumpWidget(
        _harness(
          ChatInputBar(
            roomId: 'G1',
            controller: controller,
            onSend: () {},
            panelConfig: const TfMessagePanelConfig(sendButton: 'hidden'),
          ),
          size: const Size(1024, 768),
        ),
      );
      expect(find.byIcon(Icons.send), findsNothing);
    });

    testWidgets('send_button text renders FilledButton.tonal', (tester) async {
      final controller = TextEditingController(text: 'hello');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _harness(
          ChatInputBar(
            roomId: 'G1',
            controller: controller,
            onSend: () {},
            panelConfig: const TfMessagePanelConfig(sendButton: 'text'),
          ),
        ),
      );

      expect(find.byType(FilledButton), findsOneWidget);
      expect(find.text('Send'), findsOneWidget);
    });
  });

  group('chat_detail layout blocks', () {
    testWidgets('registers all 7 blocks and renders top & aside slots in scope', (
      tester,
    ) async {
      registerChatDetailLayoutBlocks();

      for (final type in const [
        'chat_header',
        'group_notice',
        'pinned_essence',
        'message_panel',
        'member_list',
        'group_profile_card',
        'shared_files',
      ]) {
        expect(TfLayoutBlockRegistry.builderFor(type), isNotNull);
      }

      TfMessagePanelConfig? receivedConfig;
      int? tappedUserUid;
      bool openedProfile = false;

      final topSlot = TfSlotLayout(
        blocks: const [
          TfLayoutBlock(id: 'h', type: 'chat_header'),
          TfLayoutBlock(id: 'n', type: 'group_notice'),
          TfLayoutBlock(id: 'p', type: 'pinned_essence'),
        ],
      );
      final asideSlot = TfSlotLayout(
        blocks: const [
          TfLayoutBlock(id: 'gp', type: 'group_profile_card'),
          TfLayoutBlock(id: 'ml', type: 'member_list'),
          TfLayoutBlock(id: 'sf', type: 'shared_files'),
        ],
      );
      const mpBlock = TfLayoutBlock(
        id: 'mp',
        type: 'message_panel',
        variant: 'cards',
      );

      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => TfChatDetailScope(
              room: _room(type: ChatType.group),
              headerBuilder: (_) => const Text('scope-header'),
              noticeWidget: const Text('scope-notice'),
              pinnedEssenceWidget: const Text('scope-essence'),
              messagePanelBuilder: (_, cfg) {
                receivedConfig = cfg;
                return const Text('scope-message-panel');
              },
              groupMembers: const [MentionUser(id: '42', username: 'Zoe')],
              groupMemberCount: 12,
              groupDescription: 'Build cool things',
              sharedFiles: [
                _msg(
                  id: 9,
                  text: '',
                  type: MessageType.file,
                  media: const MessageMedia(
                    path: 'hash',
                    fileName: 'spec.pdf',
                    fileSize: 2048,
                  ),
                ),
              ],
              onOpenGroupProfile: () => openedProfile = true,
              onOpenUser: (uid) => tappedUserUid = uid,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: Column(
                    children: [
                      TfSlotRenderer(
                        slot: topSlot,
                        page: 'chat_detail',
                        size: TfLayoutSize.expanded,
                        config: TfLayoutConfig.builtIn,
                      ),
                      Builder(
                        builder: (blockCtx) => TfLayoutBlockRegistry.build(
                          blockCtx,
                          mpBlock,
                          const TfLayoutBlockContext(
                            page: 'chat_detail',
                            size: TfLayoutSize.expanded,
                            config: TfLayoutConfig.builtIn,
                          ),
                        ),
                      ),
                      TfSlotRenderer(
                        slot: asideSlot,
                        page: 'chat_detail',
                        size: TfLayoutSize.expanded,
                        config: TfLayoutConfig.builtIn,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp.router(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('scope-header'), findsOneWidget);
      expect(find.text('scope-notice'), findsOneWidget);
      expect(find.text('scope-essence'), findsOneWidget);
      expect(find.text('scope-message-panel'), findsOneWidget);
      expect(receivedConfig?.variant, 'cards');
      expect(find.text('Dev Group'), findsOneWidget);
      expect(find.text('Build cool things'), findsOneWidget);
      expect(find.text('Members: 12'), findsOneWidget);
      expect(find.text('Zoe'), findsOneWidget);
      expect(find.text('spec.pdf'), findsOneWidget);

      await tester.tap(find.text('Zoe'));
      expect(tappedUserUid, 42);

      await tester.tap(find.text('Group Profile'));
      expect(openedProfile, isTrue);
    });
  });
}
