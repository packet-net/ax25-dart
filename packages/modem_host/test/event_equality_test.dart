import 'dart:typed_data';

import 'package:modem_host/modem_host.dart';
import 'package:test/test.dart';

void main() {
  final alice = LinkAddress.fromAscii('ALICE');
  final bob = LinkAddress.fromAscii('BOB');
  final carol = LinkAddress.fromAscii('CAROL');
  final bobKey = LinkAddress.fromKey(bob.key);

  void equalValue(Object a, Object b) {
    expect(a == b, isTrue);
    expect(b == a, isTrue);
    expect(a.hashCode, b.hashCode);
  }

  void differentValue(Object a, Object b) {
    expect(a == b, isFalse);
    expect(b == a, isFalse);
  }

  test('ReceivingEvent value equality', () {
    const a = ReceivingEvent(from: null, expectedEnd: Duration(seconds: 1));
    const b = ReceivingEvent(from: null, expectedEnd: Duration(seconds: 1));
    equalValue(a, b);
    differentValue(a, const ReceivingEvent(from: null, expectedEnd: Duration(seconds: 2)));
    differentValue(a, ReceivingEvent(from: alice, expectedEnd: const Duration(seconds: 1)));
  });

  test('BurstFinishedEvent value equality', () {
    const a = BurstFinishedEvent(from: null, decoded: true);
    const b = BurstFinishedEvent(from: null, decoded: true);
    equalValue(a, b);
    differentValue(a, const BurstFinishedEvent(from: null, decoded: false));
    differentValue(a, BurstFinishedEvent(from: bob, decoded: true));
  });

  test('TransmittedEvent value equality covers every field', () {
    final base = TransmittedEvent(
      tag: 1,
      address: bob,
      burst: 2,
      format: 3,
      rateBitsPerSecond: 1200,
      airtime: const Duration(milliseconds: 10),
      time: const Duration(seconds: 4),
      replyWaitTypical: const Duration(milliseconds: 100),
      replyWaitUpper: const Duration(milliseconds: 200),
    );
    final same = TransmittedEvent(
      tag: 1,
      address: bob,
      burst: 2,
      format: 3,
      rateBitsPerSecond: 1200,
      airtime: const Duration(milliseconds: 10),
      time: const Duration(seconds: 4),
      replyWaitTypical: const Duration(milliseconds: 100),
      replyWaitUpper: const Duration(milliseconds: 200),
    );
    equalValue(base, same);
    for (final variant in <TransmittedEvent>[
      TransmittedEvent(
        tag: 9,
        address: bob,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: alice,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 3,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 2,
        format: null,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 2400,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 11),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 5),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 101),
        replyWaitUpper: const Duration(milliseconds: 200),
      ),
      TransmittedEvent(
        tag: 1,
        address: bob,
        burst: 2,
        format: 3,
        rateBitsPerSecond: 1200,
        airtime: const Duration(milliseconds: 10),
        time: const Duration(seconds: 4),
        replyWaitTypical: const Duration(milliseconds: 100),
        replyWaitUpper: const Duration(milliseconds: 201),
      ),
    ]) {
      differentValue(base, variant);
    }
  });

  test('DroppedEvent value equality', () {
    const a = DroppedEvent(tag: 7, reason: DropReason.expired);
    const b = DroppedEvent(tag: 7, reason: DropReason.expired);
    equalValue(a, b);
    differentValue(a, const DroppedEvent(tag: 8, reason: DropReason.expired));
    differentValue(a, const DroppedEvent(tag: 7, reason: DropReason.cancelled));
  });

  test('ReceivedEvent value equality compares the datagram bytes and every field', () {
    ReceivedEvent make({
      List<int>? datagram,
      LinkAddress? from,
      int protocol = 0xCC,
      Addressing addressing = Addressing.toThisStation,
      LinkAddress? forAddress,
      double? qualityDb,
    }) =>
        ReceivedEvent(
          datagram: Uint8List.fromList(datagram ?? <int>[1, 2, 3]),
          from: from,
          protocol: protocol,
          addressing: addressing,
          forAddress: forAddress,
          qualityDb: qualityDb,
        );

    final base = make(from: alice, forAddress: bobKey, qualityDb: 12.5);
    final same = make(from: alice, forAddress: bobKey, qualityDb: 12.5);
    equalValue(base, same);
    for (final variant in <ReceivedEvent>[
      make(datagram: <int>[1, 2, 4], from: alice, forAddress: bobKey, qualityDb: 12.5),
      make(from: bob, forAddress: bobKey, qualityDb: 12.5),
      make(from: alice, protocol: 0xCD, forAddress: bobKey, qualityDb: 12.5),
      make(from: alice, addressing: Addressing.toEveryone, forAddress: bobKey, qualityDb: 12.5),
      make(from: alice, forAddress: null, qualityDb: 12.5),
      make(from: alice, forAddress: bobKey, qualityDb: 12.6),
    ]) {
      differentValue(base, variant);
    }
  });

  test('PathReportEvent value equality compares every field', () {
    final base = PathReportEvent(address: bob, recommendedFormat: 1, failed: false);
    final same = PathReportEvent(address: bob, recommendedFormat: 1, failed: false);
    equalValue(base, same);
    differentValue(base, PathReportEvent(address: carol, recommendedFormat: 1, failed: false));
    differentValue(base, PathReportEvent(address: bob, recommendedFormat: null, failed: false));
    differentValue(base, PathReportEvent(address: bob, recommendedFormat: 1, failed: true));
  });

  test('BurstNotDecodedEvent value equality compares tags by content', () {
    final base = BurstNotDecodedEvent(address: bob, tags: <int>[1, 2]);
    final same = BurstNotDecodedEvent(address: bob, tags: <int>[1, 2]);
    equalValue(base, same);
    differentValue(base, BurstNotDecodedEvent(address: carol, tags: <int>[1, 2]));
    differentValue(base, BurstNotDecodedEvent(address: bob, tags: <int>[1, 3]));
    differentValue(base, BurstNotDecodedEvent(address: bob, tags: <int>[1, 2, 3]));
  });

  test('LinkStateEvent value equality covers every field', () {
    LinkStateEvent make({
      LinkAddress? address,
      bool located = true,
      int? format = 0,
      double? rate = 1200,
      double? recommendedRate = 600,
      int datagramRoom = 256,
      LinkKnowledge knowledge = LinkKnowledge.ownEstimate,
      Duration age = const Duration(seconds: 1),
      bool gone = false,
      int burstRoom = 300,
      LinkPathState? pathState = LinkPathState.up,
      Duration? replyWaitTypical = const Duration(milliseconds: 100),
      Duration? replyWaitUpper = const Duration(milliseconds: 200),
    }) =>
        LinkStateEvent(
          address: address ?? bob,
          located: located,
          format: format,
          rateBitsPerSecond: rate,
          recommendedRateBitsPerSecond: recommendedRate,
          datagramRoom: datagramRoom,
          knowledge: knowledge,
          age: age,
          gone: gone,
          burstRoom: burstRoom,
          pathState: pathState,
          replyWaitTypical: replyWaitTypical,
          replyWaitUpper: replyWaitUpper,
        );

    final base = make();
    equalValue(base, make());
    for (final variant in <LinkStateEvent>[
      make(address: carol),
      make(located: false),
      make(format: 1),
      make(rate: 2400),
      make(recommendedRate: null),
      make(datagramRoom: 257),
      make(knowledge: LinkKnowledge.report),
      make(age: const Duration(seconds: 2)),
      make(gone: true),
      make(burstRoom: 301),
      make(pathState: LinkPathState.gone),
      make(replyWaitTypical: const Duration(milliseconds: 101)),
      make(replyWaitUpper: const Duration(milliseconds: 201)),
    ]) {
      differentValue(base, variant);
    }
  });

  test('ChannelBusyEvent value equality', () {
    const a = ChannelBusyEvent(busy: true);
    const b = ChannelBusyEvent(busy: true);
    equalValue(a, b);
    differentValue(a, const ChannelBusyEvent(busy: false));
  });

  test('ChannelOccupancyShare value equality', () {
    const a = ChannelOccupancyShare(busy: 0.5, own: 0.2, othersRead: 0.2, unreadable: 0.1);
    const b = ChannelOccupancyShare(busy: 0.5, own: 0.2, othersRead: 0.2, unreadable: 0.1);
    equalValue(a, b);
    differentValue(a, const ChannelOccupancyShare(busy: 0.6, own: 0.2, othersRead: 0.2, unreadable: 0.1));
    differentValue(a, const ChannelOccupancyShare(busy: 0.5, own: 0.3, othersRead: 0.1, unreadable: 0.1));
    differentValue(a, const ChannelOccupancyShare(busy: 0.5, own: 0.2, othersRead: 0.3, unreadable: 0.0));
    differentValue(a, const ChannelOccupancyShare(busy: 0.5, own: 0.2, othersRead: 0.2, unreadable: 0.2));
  });

  test('ChannelOccupancyEvent value equality', () {
    const share = ChannelOccupancyShare(busy: 0.5, own: 0.2, othersRead: 0.2, unreadable: 0.1);
    const otherShare = ChannelOccupancyShare(busy: 0.1, own: 0.0, othersRead: 0.1, unreadable: 0.0);
    const base = ChannelOccupancyEvent(
      time: Duration(seconds: 10),
      lastMinute: share,
      lastTenMinutes: share,
    );
    equalValue(
      base,
      const ChannelOccupancyEvent(time: Duration(seconds: 10), lastMinute: share, lastTenMinutes: share),
    );
    differentValue(
      base,
      const ChannelOccupancyEvent(time: Duration(seconds: 11), lastMinute: share, lastTenMinutes: share),
    );
    differentValue(
      base,
      const ChannelOccupancyEvent(time: Duration(seconds: 10), lastMinute: otherShare, lastTenMinutes: share),
    );
    differentValue(
      base,
      const ChannelOccupancyEvent(time: Duration(seconds: 10), lastMinute: share, lastTenMinutes: otherShare),
    );
  });

  test('CongestionEvent value equality', () {
    final a = CongestionEvent(address: bob, writable: false);
    final b = CongestionEvent(address: bob, writable: false);
    equalValue(a, b);
    differentValue(a, CongestionEvent(address: carol, writable: false));
    differentValue(a, CongestionEvent(address: bob, writable: true));
  });
}
