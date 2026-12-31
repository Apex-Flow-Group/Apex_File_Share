import 'package:apex_file_share/core/reachability.dart';
import 'package:flutter_test/flutter_test.dart';

/// Hearing a device is not reaching it (owner decision, 2026-12-14).
void main() {
  group('Reachability', () {
    late bool answers;
    late Map<String, ({String ip, int port})> heard;
    late int changes;
    late int probes;
    late Reachability reach;

    setUp(() {
      answers = false;
      heard = {'a': (ip: '192.168.8.111', port: 4000)};
      changes = 0;
      probes = 0;
      reach = Reachability(
        onChange: () => changes++,
        address: (id) => heard[id],
        probe: (ip, port) async {
          probes++;
          return answers;
        },
        every: const Duration(milliseconds: 20),
      );
      addTearDown(reach.clear);
    });

    test('lost until a quiet check reaches it', () async {
      reach.lost('a');
      expect(reach.isLost('a'), isTrue);
      expect(changes, 1);
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(probes, greaterThan(0));
      expect(reach.isLost('a'), isTrue);

      answers = true;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reach.isLost('a'), isFalse);
      expect(changes, 2);
      final after = probes;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(probes, after, reason: 'nothing is checked once every device is reached');
    });

    test('a send that reaches it clears it at once', () {
      reach.lost('a');
      reach.reached('a');
      expect(reach.isLost('a'), isFalse);
      expect(changes, 2);
      reach.reached('a');
      expect(changes, 2, reason: 'a device not lost changes nothing');
    });

    test('a device heard at another address is dropped, and that address is not checked', () async {
      reach.lost('a');
      heard['a'] = (ip: '192.168.8.50', port: 22);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reach.isLost('a'), isFalse);
      expect(probes, 0);
    });

    test('a device no longer heard is dropped, not checked', () async {
      reach.lost('a');
      heard.clear();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(reach.isLost('a'), isFalse);
      expect(probes, 0);
    });
  });
}
