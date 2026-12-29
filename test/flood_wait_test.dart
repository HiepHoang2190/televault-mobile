import 'package:flutter_test/flutter_test.dart';
import 'package:televault/utils/flood_wait.dart';

void main() {
  test('parseFloodWaitSeconds extracts seconds from TDLib flood errors', () {
    expect(parseFloodWaitSeconds(Exception('FLOOD_WAIT_12')), 12);
    expect(parseFloodWaitSeconds(Exception('FLOOD_PREMIUM_WAIT_45')), 45);
    expect(parseFloodWaitSeconds('Too Many Requests: retry after 19'), 19);
    expect(parseFloodWaitSeconds('HTTP 429 rate limited'), 30);
    expect(parseFloodWaitSeconds('429 Too Many Requests'), 30);
    expect(parseFloodWaitSeconds('Message 429 not found'), isNull);
    expect(parseFloodWaitSeconds(Exception('Network timeout')), isNull);
    expect(parseFloodWaitSeconds(null), isNull);
  });
}
