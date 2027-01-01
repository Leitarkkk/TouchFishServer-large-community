import 'blocks/account_blocks.dart';
import 'blocks/announcement_blocks.dart';
import 'blocks/chat_blocks.dart';
import 'blocks/chat_detail_blocks.dart';
import 'blocks/forum_blocks.dart';

void registerAllLayoutBlocks() {
  registerChatLayoutBlocks();
  registerChatDetailLayoutBlocks();
  registerForumLayoutBlocks();
  registerAnnouncementLayoutBlocks();
  registerAccountLayoutBlocks();
}
