import 'dart:async';

import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

class EventCollector {
  final List<ModemEvent> all = <ModemEvent>[];
  bool done = false;
  late final StreamSubscription<ModemEvent> _subscription;

  EventCollector(Stream<ModemEvent> stream) {
    _subscription = stream.listen(
      all.add,
      onDone: () {
        done = true;
      },
    );
  }

  Future<List<ModemEvent>> take() async {
    await pumpEventQueue();
    final result = List<ModemEvent>.of(all);
    all.clear();
    return result;
  }

  Future<void> dispose() => _subscription.cancel();
}

final LinkAddress alice = LinkAddress.fromAscii('ALICE');
final LinkAddress bob = LinkAddress.fromAscii('BOB');
final LinkAddress carol = LinkAddress.fromAscii('CAROL');
final LinkAddress dave = LinkAddress.fromAscii('DAVE');

const int protocolAx25 = 0;
