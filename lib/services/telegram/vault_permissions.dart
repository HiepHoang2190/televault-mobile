/// Determine whether a TDLib supergroup member status represents the creator
/// (owner) of a TeleVault channel.
bool isCreatorSupergroupStatus(Map<String, dynamic>? status) {
  if (status == null) return false;
  return status['@type'] == 'chatMemberStatusCreator';
}

/// Determine whether a TDLib supergroup member status grants write/post access
/// to a Shared Vault channel.
bool isWritableSupergroupStatus(Map<String, dynamic>? status) {
  if (status == null) return false;
  final type = status['@type'];
  if (type == 'chatMemberStatusCreator') return true;
  if (type == 'chatMemberStatusAdministrator') {
    final rights = status['rights'] as Map<String, dynamic>?;
    return rights?['can_post_messages'] == true;
  }
  return false;
}

/// Determine whether the user has left or been banned from a supergroup channel.
bool isRemovedSupergroupStatus(Map<String, dynamic>? status) {
  if (status == null) return false;
  final type = status['@type'];
  return type == 'chatMemberStatusLeft' || type == 'chatMemberStatusBanned';
}
