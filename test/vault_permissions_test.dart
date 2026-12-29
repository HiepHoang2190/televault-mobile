import 'package:flutter_test/flutter_test.dart';
import 'package:televault/services/telegram/vault_permissions.dart';

void main() {
  test('isCreatorSupergroupStatus matches only creator', () {
    expect(isCreatorSupergroupStatus({'@type': 'chatMemberStatusCreator'}), isTrue);
    expect(isCreatorSupergroupStatus({'@type': 'chatMemberStatusAdministrator'}), isFalse);
    expect(isCreatorSupergroupStatus({'@type': 'chatMemberStatusMember'}), isFalse);
    expect(isCreatorSupergroupStatus({'@type': 'chatMemberStatusLeft'}), isFalse);
    expect(isCreatorSupergroupStatus({'@type': 'chatMemberStatusBanned'}), isFalse);
    expect(isCreatorSupergroupStatus(null), isFalse);
  });

  test('isWritableSupergroupStatus grants creator and posting admins', () {
    expect(isWritableSupergroupStatus({'@type': 'chatMemberStatusCreator'}), isTrue);
    expect(
      isWritableSupergroupStatus({
        '@type': 'chatMemberStatusAdministrator',
        'rights': {'can_post_messages': true},
      }),
      isTrue,
    );
    expect(
      isWritableSupergroupStatus({
        '@type': 'chatMemberStatusAdministrator',
        'rights': {'can_post_messages': false},
      }),
      isFalse,
    );
    expect(
      isWritableSupergroupStatus({'@type': 'chatMemberStatusAdministrator'}),
      isFalse,
    );
    expect(isWritableSupergroupStatus({'@type': 'chatMemberStatusMember'}), isFalse);
    expect(isWritableSupergroupStatus(null), isFalse);
  });

  test('isRemovedSupergroupStatus matches left and banned', () {
    expect(isRemovedSupergroupStatus({'@type': 'chatMemberStatusLeft'}), isTrue);
    expect(isRemovedSupergroupStatus({'@type': 'chatMemberStatusBanned'}), isTrue);
    expect(isRemovedSupergroupStatus({'@type': 'chatMemberStatusMember'}), isFalse);
    expect(isRemovedSupergroupStatus({'@type': 'chatMemberStatusCreator'}), isFalse);
    expect(isRemovedSupergroupStatus(null), isFalse);
  });
}
