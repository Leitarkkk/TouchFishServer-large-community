/// Layout v1 block / page / slot specification metadata.
///
/// This file mirrors `docs/api/layout-blocks.json` (single source of truth).
/// A sync test compares these constants against the JSON manifest.
library;

const int kLayoutMaxBlocksPerPageSize = 24;
const int kLayoutMaxStyles = 16;
const int kLayoutMaxFreeCanvasHeight = 6000;
const int kLayoutMaxTitle = 60;
const int kLayoutMaxCustomNoteBody = 2000;
const int kLayoutMaxStyleId = 48;
const int kLayoutMaxStyleName = 40;
const int kLayoutMinFreeDesignWidth = 200;
const int kLayoutMaxFreeDesignWidth = 4096;
const int kLayoutMaxUrl = 512;

const List<String> kLayoutBranches = [
  'chat',
  'announcement',
  'forum',
  'account',
  'admin',
];

const List<String> kLayoutHomeValues = [
  'chat',
  'announcement',
  'forum',
  'account',
];

const List<String> kLayoutAppBarItems = ['brand', 'title', 'search', 'account'];

const List<String> kLayoutVisibleTo = ['all', 'member', 'admin', 'root'];

const List<String> kLayoutSizeNames = ['compact', 'medium', 'expanded'];

const Map<String, int> kLayoutDefaultDesignWidths = {
  'compact': 390,
  'medium': 768,
  'expanded': 1280,
};

int kDefaultDesignWidthForSizeName(String size) =>
    kLayoutDefaultDesignWidths[size] ?? 390;

class TfBlockSpec {
  final String type;
  final String label;
  final List<String> variants;
  final int defaultSpan;
  final int minWidth;
  final int minHeight;
  final int defaultHeight;
  final bool allowOverlap;
  final String defaultVisibleTo;
  final bool fullWidthOnCompact;
  final List<String> lockedEntries;
  final Map<String, dynamic> params;

  const TfBlockSpec({
    required this.type,
    this.label = '',
    this.variants = const [],
    this.defaultSpan = 12,
    this.minWidth = 0,
    this.minHeight = 0,
    this.defaultHeight = 120,
    this.allowOverlap = false,
    this.defaultVisibleTo = 'all',
    this.fullWidthOnCompact = false,
    this.lockedEntries = const [],
    this.params = const {},
  });
}

class TfSlotSpec {
  final String name;
  final List<String> sizes;
  final List<String> blocks;
  final List<String> required;

  const TfSlotSpec({
    required this.name,
    this.sizes = const [],
    this.blocks = const [],
    this.required = const [],
  });
}

class TfPageSpec {
  final String page;
  final List<String> sizes;
  final List<String> reservedSizes;
  final String mediumFallback;
  final Map<String, TfSlotSpec> slots;

  const TfPageSpec({
    required this.page,
    this.sizes = const [],
    this.reservedSizes = const [],
    this.mediumFallback = 'compact',
    this.slots = const {},
  });

  /// Sizes accepted in `pages.<page>` including reserved (always null) sizes.
  List<String> get allSizes => [...sizes, ...reservedSizes];
}

const Map<String, TfBlockSpec> kLayoutBlocks = {
  'masthead': TfBlockSpec(
    type: 'masthead',
    label: '报头与发刊',
    variants: ['editorial', 'center', 'compact'],
    defaultSpan: 12,
    minWidth: 240,
    minHeight: 80,
    defaultHeight: 120,
    allowOverlap: true,
    defaultVisibleTo: 'all',
  ),
  'custom_note': TfBlockSpec(
    type: 'custom_note',
    label: '自定义公告',
    defaultSpan: 6,
    minWidth: 200,
    minHeight: 120,
    defaultHeight: 180,
    allowOverlap: true,
    defaultVisibleTo: 'all',
    params: {
      'body': {
        'type': 'string',
        'max_length': 2000,
        'multiline': true,
        'default': '',
      },
    },
  ),
  'search_bar': TfBlockSpec(
    type: 'search_bar',
    label: '搜索栏',
    defaultSpan: 4,
    minWidth: 200,
    minHeight: 56,
    defaultHeight: 64,
    defaultVisibleTo: 'all',
    params: {
      'placeholder': {'type': 'string', 'max_length': 40, 'default': ''},
    },
  ),
  'invite_card': TfBlockSpec(
    type: 'invite_card',
    label: '邀请通行证',
    defaultSpan: 4,
    minWidth: 220,
    minHeight: 110,
    defaultHeight: 160,
    defaultVisibleTo: 'all',
  ),
  'community_pulse': TfBlockSpec(
    type: 'community_pulse',
    label: '7 日社区脉搏',
    defaultSpan: 4,
    minWidth: 220,
    minHeight: 140,
    defaultHeight: 220,
    defaultVisibleTo: 'all',
  ),
  'announcement_ticker': TfBlockSpec(
    type: 'announcement_ticker',
    label: '公告滚动条',
    defaultSpan: 12,
    minWidth: 220,
    minHeight: 44,
    defaultHeight: 56,
    defaultVisibleTo: 'all',
  ),
  'pinned_chats': TfBlockSpec(
    type: 'pinned_chats',
    label: '置顶会话',
    defaultSpan: 12,
    minWidth: 220,
    minHeight: 80,
    defaultHeight: 140,
    defaultVisibleTo: 'all',
    params: {
      'max_items': {'type': 'int', 'min': 1, 'max': 20, 'default': 5},
    },
  ),
  'conversation_list': TfBlockSpec(
    type: 'conversation_list',
    label: '会话列表',
    variants: ['comfortable', 'compact', 'card'],
    defaultSpan: 12,
    minWidth: 300,
    minHeight: 240,
    defaultHeight: 600,
    defaultVisibleTo: 'all',
  ),
  'welcome_card': TfBlockSpec(
    type: 'welcome_card',
    label: '欢迎卡片',
    defaultSpan: 12,
    minWidth: 280,
    minHeight: 180,
    defaultHeight: 320,
    defaultVisibleTo: 'all',
  ),
  'chat_header': TfBlockSpec(
    type: 'chat_header',
    label: '会话顶栏',
    defaultSpan: 12,
    minWidth: 280,
    minHeight: 56,
    defaultHeight: 64,
    defaultVisibleTo: 'all',
  ),
  'group_notice': TfBlockSpec(
    type: 'group_notice',
    label: '群公告',
    defaultSpan: 12,
    minWidth: 240,
    minHeight: 44,
    defaultHeight: 64,
    defaultVisibleTo: 'all',
  ),
  'pinned_essence': TfBlockSpec(
    type: 'pinned_essence',
    label: '群精华',
    defaultSpan: 12,
    minWidth: 240,
    minHeight: 60,
    defaultHeight: 96,
    defaultVisibleTo: 'all',
    params: {
      'max_items': {'type': 'int', 'min': 1, 'max': 20, 'default': 5},
    },
  ),
  'message_panel': TfBlockSpec(
    type: 'message_panel',
    label: '消息面板',
    variants: ['bubbles', 'flat', 'cards'],
    defaultSpan: 12,
    minWidth: 320,
    minHeight: 360,
    defaultHeight: 640,
    defaultVisibleTo: 'all',
    fullWidthOnCompact: true,
    params: {
      'bubble': {
        'type': 'object',
        'fields': {
          'shape': {
            'type': 'enum',
            'values': ['rounded', 'square', 'pill'],
            'default': 'rounded',
          },
          'tail': {'type': 'bool', 'default': true},
          'self_style': {'type': 'style_ref', 'default': ''},
          'other_style': {'type': 'style_ref', 'default': ''},
        },
      },
      'density': {
        'type': 'enum',
        'values': ['compact', 'normal', 'comfortable'],
        'default': 'normal',
      },
      'show_avatars': {
        'type': 'enum',
        'values': ['always', 'group_only', 'never'],
        'default': 'group_only',
      },
      'show_names': {'type': 'bool', 'default': true},
      'time_divider': {
        'type': 'enum',
        'values': ['auto', 'always', 'never'],
        'default': 'auto',
      },
      'composer': {
        'type': 'object',
        'fields': {
          'style': {'type': 'style_ref', 'default': ''},
          'toolbar': {
            'type': 'array',
            'items': {
              'type': 'enum',
              'values': ['emoji', 'file', 'image', 'mention'],
            },
            'max_items': 4,
            'unique': true,
            'default': ['emoji', 'file', 'image', 'mention'],
          },
          'send_button': {
            'type': 'enum',
            'values': ['icon', 'text', 'hidden'],
            'default': 'icon',
          },
        },
      },
    },
  ),
  'member_list': TfBlockSpec(
    type: 'member_list',
    label: '群成员列表',
    defaultSpan: 12,
    minWidth: 220,
    minHeight: 200,
    defaultHeight: 360,
    defaultVisibleTo: 'all',
  ),
  'group_profile_card': TfBlockSpec(
    type: 'group_profile_card',
    label: '群资料卡',
    defaultSpan: 12,
    minWidth: 220,
    minHeight: 160,
    defaultHeight: 240,
    defaultVisibleTo: 'all',
  ),
  'shared_files': TfBlockSpec(
    type: 'shared_files',
    label: '共享文件',
    defaultSpan: 12,
    minWidth: 220,
    minHeight: 160,
    defaultHeight: 240,
    defaultVisibleTo: 'all',
  ),
  'announcement_feed': TfBlockSpec(
    type: 'announcement_feed',
    label: '公告列表',
    variants: ['list', 'card', 'timeline'],
    defaultSpan: 12,
    minWidth: 300,
    minHeight: 240,
    defaultHeight: 520,
    defaultVisibleTo: 'all',
    params: {
      'page_size': {'type': 'int', 'min': 5, 'max': 50, 'default': 20},
    },
  ),
  'pinned_announcement': TfBlockSpec(
    type: 'pinned_announcement',
    label: '置顶公告',
    defaultSpan: 12,
    minWidth: 260,
    minHeight: 120,
    defaultHeight: 180,
    defaultVisibleTo: 'all',
  ),
  'topic_stream': TfBlockSpec(
    type: 'topic_stream',
    label: '帖子流',
    variants: ['editorial', 'magazine', 'compact'],
    defaultSpan: 8,
    minWidth: 320,
    minHeight: 240,
    defaultHeight: 560,
    defaultVisibleTo: 'all',
    params: {
      'page_size': {'type': 'int', 'min': 5, 'max': 50, 'default': 20},
    },
  ),
  'board_directory': TfBlockSpec(
    type: 'board_directory',
    label: '版块目录',
    variants: ['index', 'row', 'grid'],
    defaultSpan: 4,
    minWidth: 220,
    minHeight: 180,
    defaultHeight: 260,
    defaultVisibleTo: 'all',
  ),
  'pending_boards': TfBlockSpec(
    type: 'pending_boards',
    label: '待审核版块',
    defaultSpan: 4,
    minWidth: 260,
    minHeight: 160,
    defaultHeight: 240,
    defaultVisibleTo: 'admin',
  ),
  'profile_card': TfBlockSpec(
    type: 'profile_card',
    label: '个人资料卡',
    variants: ['banner', 'compact', 'centered'],
    defaultSpan: 12,
    minWidth: 260,
    minHeight: 160,
    defaultHeight: 240,
    defaultVisibleTo: 'all',
  ),
  'quick_actions': TfBlockSpec(
    type: 'quick_actions',
    label: '快捷操作',
    defaultSpan: 12,
    minWidth: 260,
    minHeight: 100,
    defaultHeight: 140,
    defaultVisibleTo: 'all',
  ),
  'settings_entries': TfBlockSpec(
    type: 'settings_entries',
    label: '设置入口',
    defaultSpan: 12,
    minWidth: 280,
    minHeight: 200,
    defaultHeight: 420,
    defaultVisibleTo: 'all',
    lockedEntries: ['change_password', 'session_devices'],
    params: {
      'order': {
        'type': 'array',
        'items': {'type': 'string', 'pattern': '^[a-z0-9_]{1,32}\$'},
        'max_items': 32,
        'unique': true,
        'default': [],
      },
      'hidden': {
        'type': 'array',
        'items': {'type': 'string', 'pattern': '^[a-z0-9_]{1,32}\$'},
        'max_items': 32,
        'unique': true,
        'default': [],
      },
    },
  ),
  'about_card': TfBlockSpec(
    type: 'about_card',
    label: '关于卡片',
    defaultSpan: 12,
    minWidth: 240,
    minHeight: 120,
    defaultHeight: 160,
    defaultVisibleTo: 'all',
  ),
  'health_chart': TfBlockSpec(
    type: 'health_chart',
    label: '健康趋势图',
    variants: ['bars', 'compact'],
    defaultSpan: 12,
    minWidth: 320,
    minHeight: 180,
    defaultHeight: 280,
    defaultVisibleTo: 'all',
    params: {
      'range': {
        'type': 'enum',
        'values': ['24h', '7d', '30d'],
        'default': '7d',
      },
    },
  ),
  'report_queue': TfBlockSpec(
    type: 'report_queue',
    label: '举报工作台',
    defaultSpan: 7,
    minWidth: 300,
    minHeight: 200,
    defaultHeight: 360,
    defaultVisibleTo: 'all',
    params: {
      'page_size': {'type': 'int', 'min': 5, 'max': 50, 'default': 10},
    },
  ),
  'ai_digest': TfBlockSpec(
    type: 'ai_digest',
    label: 'AI 摘要',
    defaultSpan: 5,
    minWidth: 280,
    minHeight: 160,
    defaultHeight: 260,
    defaultVisibleTo: 'all',
    params: {
      'max_items': {'type': 'int', 'min': 1, 'max': 10, 'default': 3},
    },
  ),
  'audit_ledger': TfBlockSpec(
    type: 'audit_ledger',
    label: '审计日志',
    defaultSpan: 7,
    minWidth: 300,
    minHeight: 200,
    defaultHeight: 360,
    defaultVisibleTo: 'all',
    params: {
      'page_size': {'type': 'int', 'min': 5, 'max': 100, 'default': 20},
    },
  ),
  'server_status': TfBlockSpec(
    type: 'server_status',
    label: '服务状态',
    defaultSpan: 4,
    minWidth: 240,
    minHeight: 160,
    defaultHeight: 240,
    defaultVisibleTo: 'all',
  ),
  'mode_switches': TfBlockSpec(
    type: 'mode_switches',
    label: '状态与开关',
    defaultSpan: 7,
    minWidth: 280,
    minHeight: 200,
    defaultHeight: 300,
    defaultVisibleTo: 'all',
  ),
};

const Map<String, TfPageSpec> kLayoutPages = {
  'chat': TfPageSpec(
    page: 'chat',
    sizes: ['compact', 'medium', 'expanded'],
    mediumFallback: 'compact',
    slots: {
      'list_header': TfSlotSpec(
        name: 'list_header',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: [
          'masthead',
          'search_bar',
          'announcement_ticker',
          'pinned_chats',
          'custom_note',
          'invite_card',
        ],
      ),
      'list': TfSlotSpec(
        name: 'list',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['conversation_list'],
        required: ['conversation_list'],
      ),
      'empty_detail': TfSlotSpec(
        name: 'empty_detail',
        sizes: ['medium', 'expanded'],
        blocks: [
          'welcome_card',
          'custom_note',
          'community_pulse',
          'announcement_ticker',
        ],
      ),
    },
  ),
  'chat_detail': TfPageSpec(
    page: 'chat_detail',
    sizes: ['compact', 'medium', 'expanded'],
    mediumFallback: 'compact',
    slots: {
      'top': TfSlotSpec(
        name: 'top',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['chat_header', 'group_notice', 'pinned_essence'],
        required: ['chat_header'],
      ),
      'main': TfSlotSpec(
        name: 'main',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['message_panel', 'custom_note'],
        required: ['message_panel'],
      ),
      'aside': TfSlotSpec(
        name: 'aside',
        sizes: ['expanded'],
        blocks: [
          'member_list',
          'group_profile_card',
          'shared_files',
          'custom_note',
        ],
      ),
    },
  ),
  'announcement': TfPageSpec(
    page: 'announcement',
    sizes: ['compact', 'medium', 'expanded'],
    mediumFallback: 'compact',
    slots: {
      'header': TfSlotSpec(
        name: 'header',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['masthead', 'custom_note', 'community_pulse'],
      ),
      'main': TfSlotSpec(
        name: 'main',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['announcement_feed', 'pinned_announcement'],
        required: ['announcement_feed'],
      ),
      'aside': TfSlotSpec(
        name: 'aside',
        sizes: ['expanded'],
        blocks: ['community_pulse', 'custom_note', 'invite_card'],
      ),
    },
  ),
  'forum': TfPageSpec(
    page: 'forum',
    sizes: ['compact', 'medium', 'expanded'],
    mediumFallback: 'expanded',
    slots: {
      'header': TfSlotSpec(
        name: 'header',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['masthead', 'search_bar'],
      ),
      'main': TfSlotSpec(
        name: 'main',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['topic_stream', 'board_directory'],
        required: ['topic_stream'],
      ),
      'aside': TfSlotSpec(
        name: 'aside',
        sizes: ['expanded'],
        blocks: [
          'board_directory',
          'search_bar',
          'community_pulse',
          'invite_card',
          'pending_boards',
          'custom_note',
        ],
      ),
    },
  ),
  'account': TfPageSpec(
    page: 'account',
    sizes: ['compact', 'medium', 'expanded'],
    mediumFallback: 'compact',
    slots: {
      'header': TfSlotSpec(
        name: 'header',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: ['profile_card'],
        required: ['profile_card'],
      ),
      'main': TfSlotSpec(
        name: 'main',
        sizes: ['compact', 'medium', 'expanded'],
        blocks: [
          'quick_actions',
          'settings_entries',
          'invite_card',
          'custom_note',
          'about_card',
        ],
        required: ['settings_entries'],
      ),
    },
  ),
  'admin': TfPageSpec(
    page: 'admin',
    sizes: ['medium', 'expanded'],
    reservedSizes: ['compact'],
    mediumFallback: 'expanded',
    slots: {
      'main': TfSlotSpec(
        name: 'main',
        sizes: ['medium', 'expanded'],
        blocks: [
          'health_chart',
          'report_queue',
          'ai_digest',
          'audit_ledger',
          'pending_boards',
          'server_status',
          'mode_switches',
          'custom_note',
        ],
      ),
      'aside': TfSlotSpec(
        name: 'aside',
        sizes: ['medium', 'expanded'],
        blocks: ['server_status', 'custom_note', 'invite_card'],
      ),
    },
  ),
};
