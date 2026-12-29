/// Prefix used by TeleVault Desktop v2.2+ to archive replaced/deleted file
/// versions inside the Telegram vault caption without deleting them.
const String kVersionArchivePrefix = '/.televault-versions/v1/';

/// Root folder name reserved for archived versions.
const String kVersionArchiveRootName = '.televault-versions';

/// Returns `true` if [path] belongs to the Desktop version archive subtree.
bool isArchivedVersionPath(String path) {
  return path.startsWith(kVersionArchivePrefix) ||
      path == '/$kVersionArchiveRootName' ||
      path == '/$kVersionArchiveRootName/' ||
      path.startsWith('/$kVersionArchiveRootName/');
}
