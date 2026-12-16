/// An in-memory fake modem for host tests.
library;

import 'dart:async';
import 'dart:typed_data';

import 'capabilities.dart';
import 'clock.dart';
import 'events.dart';
import 'link_address.dart';
import 'packet_modem.dart';
import 'validation.dart';

/// An in-memory fake modem for host tests, on an injectable clock.
///
/// [FakeModem] queues datagrams, transmits them one burst at a time on the
/// injected [Clock], and raises the events a host expects. Link state is
/// configurable per address, airtime is configurable, drops can be injected,
/// cancellation works, and [pairWith] connects two fakes so one side's
/// transmitted datagrams arrive at the other as [ReceivedEvent]s bracketed by
/// [ReceivingEvent] and [BurstFinishedEvent] when the receiving modem reports
/// [ModemCapabilities.receivingBracket].
///
/// The fake obeys the capability fields it declares: cancellation, congestion,
/// receiving brackets, sender addresses, quality and reply waits. It does not
/// simulate channel access, reports, occupancy or overhearing; it is for
/// testing hosts against the host interface.
final class FakeModem implements PacketModem {
  FakeModem({
    required Clock clock,
    this.capabilities = ModemCapabilities.adaptiveModem,
    this.airtime = const Duration(milliseconds: 100),
    int? maxQueuedPerAddress = 64,
    this.defaultFormat = 0,
    this.defaultRateBitsPerSecond = 1200,
    this.defaultDatagramRoom = 256,
    this.receiveQualityDb = 20,
  })  : _clock = clock,
        _maxQueuedPerAddress = _checkMaxQueued(maxQueuedPerAddress) {
    if (airtime.isNegative) {
      throw ArgumentError.value(airtime, 'airtime', 'Airtime must not be negative.');
    }
  }

  @override
  final ModemCapabilities capabilities;

  /// How long each burst takes on air.
  Duration airtime;

  int? _maxQueuedPerAddress;

  /// The most datagrams that may wait in one address's queue. Null means
  /// unlimited. The datagram currently transmitting is not counted.
  int? get maxQueuedPerAddress => _maxQueuedPerAddress;

  set maxQueuedPerAddress(int? value) {
    final checked = _checkMaxQueued(value);
    _maxQueuedPerAddress = checked;
    for (final address in _queuedCounts.keys.toList()) {
      final count = _queuedCounts[address] ?? 0;
      final full = checked != null && count >= checked;
      if (full) {
        if (_fullAddresses.add(address)) {
          _emitCongestion(address, writable: false);
        }
      } else if (_fullAddresses.remove(address)) {
        _emitCongestion(address, writable: true);
      }
    }
  }

  static int? _checkMaxQueued(int? value) {
    if (value != null && value < 1) {
      throw ArgumentError.value(
          value, 'maxQueuedPerAddress', 'The queue limit must be at least 1, or null for unlimited.');
    }
    return value;
  }

  /// Format used for addresses without configured link state.
  int defaultFormat;

  /// Rate used for addresses without configured link state, bits per second.
  double defaultRateBitsPerSecond;

  /// Largest datagram one burst carries for an unconfigured address.
  int defaultDatagramRoom;

  /// Quality reported to this fake's peer in [pairWith] mode, dB.
  double receiveQualityDb;

  final Clock _clock;
  final StreamController<ModemEvent> _events = StreamController<ModemEvent>.broadcast();

  String? _callsign;
  bool _closed = false;
  Future<void>? _closeFuture;
  final Map<LinkAddress, _FakeLink> _links = <LinkAddress, _FakeLink>{};
  final Map<int, LinkAddress> _addressByKey = <int, LinkAddress>{};
  final Set<LinkAddress> _sentTo = <LinkAddress>{};
  final List<_QueuedDatagram> _pendingExpedited = <_QueuedDatagram>[];
  final List<_QueuedDatagram> _pendingOrdinary = <_QueuedDatagram>[];
  final Map<LinkAddress, int> _queuedCounts = <LinkAddress, int>{};
  final Set<LinkAddress> _fullAddresses = <LinkAddress>{};
  final List<_ScheduledDrop> _scheduledDrops = <_ScheduledDrop>[];
  final List<_InjectedDrop> _injectedDrops = <_InjectedDrop>[];

  _ActiveBurst? _active;
  FakeModem? _peer;
  int _nextBurst = 0;

  @override
  Duration get now => _clock.now;

  @override
  Stream<ModemEvent> get events => _events.stream;

  void _emitCongestion(LinkAddress address, {required bool writable}) {
    if (capabilities.congestion) {
      _emit(CongestionEvent(address: address, writable: writable));
    }
  }

  /// The callsign given by the host, or null before [setIdentity].
  String? get callsign => _callsign;

  /// True once [close] has started.
  bool get isClosed => _closed;

  /// The paired modem, if [pairWith] was called.
  FakeModem? get peer => _peer;

  void _emit(ModemEvent event) {
    if (!_events.isClosed) {
      _events.add(event);
    }
  }

  @override
  IdentityResult setIdentity(String callsign) {
    if (!isValidCallsign(callsign)) {
      return IdentityResult.invalid;
    }
    final current = _callsign;
    if (current == null) {
      _callsign = callsign;
      return IdentityResult.accepted;
    }
    return current == callsign ? IdentityResult.accepted : IdentityResult.different;
  }

  /// Connects two fakes so each completed transmission arrives at the other
  /// as a [ReceivedEvent], bracketed by [ReceivingEvent] and
  /// [BurstFinishedEvent].
  ///
  /// Pairing is symmetric. Throws [StateError] if either modem is already
  /// paired with a different one.
  void pairWith(FakeModem other) {
    if (identical(other, this)) {
      throw ArgumentError.value(other, 'other', 'A fake modem cannot be paired with itself.');
    }
    if (_peer != null && !identical(_peer, other)) {
      throw StateError('This fake modem is already paired.');
    }
    if (other._peer != null && !identical(other._peer, this)) {
      throw StateError('The other fake modem is already paired.');
    }
    _peer = other;
    other._peer = this;
  }

  /// Removes this modem's pairing, on both sides.
  void unpair() {
    final other = _peer;
    _peer = null;
    if (other != null && identical(other._peer, this)) {
      other._peer = null;
    }
  }

  LinkAddress _registerAddress(LinkAddress address) {
    if (address.isEveryone) {
      return address;
    }
    return _addressByKey.putIfAbsent(address.key, () => address);
  }

  bool _sameAddress(LinkAddress a, LinkAddress b) {
    if (a.isEveryone || b.isEveryone) {
      return a.isEveryone && b.isEveryone;
    }
    return a.key == b.key;
  }

  /// Configures the link state for [address] and raises [LinkStateEvent] if
  /// the host has already sent to it.
  ///
  /// [burstRoom] defaults to [datagramRoom] when omitted. Lowering
  /// [datagramRoom] drops queued datagrams for the address that no longer fit
  /// with [DropReason.noLongerFits]. A non-adaptive modem keeps one fixed
  /// configured link state per address, so it throws [StateError] once the
  /// address has been sent to.
  void configureLink(
    LinkAddress address, {
    required int format,
    required double rateBitsPerSecond,
    required int datagramRoom,
    double? recommendedRateBitsPerSecond,
    LinkKnowledge knowledge = LinkKnowledge.ownEstimate,
    int? burstRoom,
    LinkPathState? pathState,
    Duration? replyWaitTypical,
    Duration? replyWaitUpper,
  }) {
    if (_closed) {
      return;
    }
    if (address.isEveryone) {
      throw ArgumentError.value(address, 'address', 'Everyone has no link state.');
    }
    if (_plainSentTo(address)) {
      throw StateError('A non-adaptive modem keeps one configured link state per address.');
    }
    if (format < 0 || format > 255) {
      throw ArgumentError.value(format, 'format', 'A format is 0 to 255.');
    }
    if (!rateBitsPerSecond.isFinite || rateBitsPerSecond <= 0) {
      throw ArgumentError.value(rateBitsPerSecond, 'rateBitsPerSecond', 'A rate must be positive and finite.');
    }
    if (recommendedRateBitsPerSecond != null &&
        (!recommendedRateBitsPerSecond.isFinite || recommendedRateBitsPerSecond <= 0)) {
      throw ArgumentError.value(
        recommendedRateBitsPerSecond,
        'recommendedRateBitsPerSecond',
        'A rate must be positive and finite.',
      );
    }
    if (datagramRoom < 1) {
      throw ArgumentError.value(datagramRoom, 'datagramRoom', 'Datagram room must be at least 1.');
    }
    if (burstRoom != null && burstRoom < 1) {
      throw ArgumentError.value(burstRoom, 'burstRoom', 'Burst room must be at least 1.');
    }
    if (replyWaitTypical != null && replyWaitTypical.isNegative) {
      throw ArgumentError.value(replyWaitTypical, 'replyWaitTypical', 'A reply wait must not be negative.');
    }
    if (replyWaitUpper != null && replyWaitUpper.isNegative) {
      throw ArgumentError.value(replyWaitUpper, 'replyWaitUpper', 'A reply wait must not be negative.');
    }
    if (replyWaitTypical != null && replyWaitUpper != null && replyWaitUpper < replyWaitTypical) {
      throw ArgumentError.value(
          replyWaitUpper, 'replyWaitUpper', 'The upper reply wait must not be below the typical one.');
    }
    final resolved = _registerAddress(address);
    final next = _FakeLink(
      format: format,
      rateBitsPerSecond: rateBitsPerSecond,
      recommendedRateBitsPerSecond: capabilities.adaptive ? recommendedRateBitsPerSecond : null,
      datagramRoom: datagramRoom,
      knowledge: capabilities.adaptive ? knowledge : LinkKnowledge.configured,
      located: true,
      gone: false,
      updatedAt: _clock.now,
      burstRoom: burstRoom ?? datagramRoom,
      pathState: pathState,
      replyWaitTypical: replyWaitTypical,
      replyWaitUpper: replyWaitUpper,
    );
    final old = _links[resolved];
    if (old != null && old.sameAs(next)) {
      return;
    }
    _links[resolved] = next;
    if (_sentTo.contains(resolved)) {
      _emit(next.toEvent(resolved, _clock.now, replyWait: capabilities.replyWait));
    }
    _dropQueuedWhere(
      (entry) => _sameAddress(entry.to, resolved) && entry.datagram.length > datagramRoom,
      DropReason.noLongerFits,
    );
  }

  bool _plainSentTo(LinkAddress address) => !capabilities.adaptive && _sentTo.any((sent) => sent.key == address.key);

  /// Marks [address] forgotten: not located, gone, with no format or rate.
  ///
  /// Datagrams already queued for the address are not dropped: a modem that
  /// has forgotten where an address lives still sends its traffic to everyone
  /// marked for that address. A non-adaptive modem cannot forget a configured
  /// link and throws [StateError].
  void forgetLink(LinkAddress address) {
    if (_closed) {
      return;
    }
    if (address.isEveryone) {
      throw ArgumentError.value(address, 'address', 'Everyone has no link state.');
    }
    if (!capabilities.adaptive) {
      throw StateError('A non-adaptive modem keeps one configured link state per address.');
    }
    final resolved = _registerAddress(address);
    final old = _links[resolved];
    if (old == null && !_sentTo.contains(resolved)) {
      _links[resolved] = _FakeLink(
        format: null,
        rateBitsPerSecond: null,
        recommendedRateBitsPerSecond: null,
        datagramRoom: defaultDatagramRoom,
        knowledge: LinkKnowledge.firstContact,
        located: false,
        gone: true,
        updatedAt: _clock.now,
        burstRoom: defaultDatagramRoom,
        pathState: LinkPathState.gone,
      );
      return;
    }
    final next = _FakeLink(
      format: null,
      rateBitsPerSecond: null,
      recommendedRateBitsPerSecond: null,
      datagramRoom: defaultDatagramRoom,
      knowledge: LinkKnowledge.firstContact,
      located: false,
      gone: true,
      updatedAt: _clock.now,
      burstRoom: defaultDatagramRoom,
      pathState: LinkPathState.gone,
    );
    _links[resolved] = next;
    if (_sentTo.contains(resolved)) {
      _emit(next.toEvent(resolved, _clock.now, replyWait: capabilities.replyWait));
    }
  }

  /// The next [count] accepted datagrams are dropped with [reason] after
  /// [delay], instead of being transmitted.
  ///
  /// A zero delay raises the [DroppedEvent] during [send]. A queued drop with
  /// a non-zero delay can still be cancelled, which raises
  /// [DropReason.cancelled] instead.
  void injectDrops(int count, {DropReason reason = DropReason.expired, Duration delay = Duration.zero}) {
    if (count < 1) {
      throw ArgumentError.value(count, 'count', 'Count must be at least 1.');
    }
    if (delay.isNegative) {
      throw ArgumentError.value(delay, 'delay', 'Delay must not be negative.');
    }
    _injectedDrops.add(_InjectedDrop(count, reason, delay));
  }

  _FakeLink _linkFor(LinkAddress address) {
    final existing = _links[address];
    if (existing != null) {
      return existing;
    }
    final created = _FakeLink(
      format: defaultFormat,
      rateBitsPerSecond: defaultRateBitsPerSecond,
      recommendedRateBitsPerSecond: capabilities.adaptive ? defaultRateBitsPerSecond : null,
      datagramRoom: defaultDatagramRoom,
      knowledge: capabilities.adaptive ? LinkKnowledge.ownEstimate : LinkKnowledge.configured,
      located: true,
      gone: false,
      updatedAt: _clock.now,
      burstRoom: defaultDatagramRoom,
    );
    _links[address] = created;
    return created;
  }

  @override
  SendAnswer send(
    List<int> datagram, {
    required LinkAddress to,
    required LinkAddress from,
    required int protocol,
    required int tag,
    bool reportWanted = false,
    SendPriority priority = SendPriority.ordinary,
  }) {
    final bytes = copyDatagram(datagram);
    validateSendArguments(from: from, protocol: protocol);
    if (_closed) {
      throw StateError('The modem is closed.');
    }
    if (_callsign == null) {
      return const SendNoIdentity();
    }
    final resolved = _registerAddress(to);
    final link = _linkFor(resolved);
    if (bytes.length > link.datagramRoom) {
      return SendTooLarge(size: bytes.length, maximumRoom: link.datagramRoom);
    }
    final limit = maxQueuedPerAddress;
    final queued = _queuedCounts[resolved] ?? 0;
    if (limit != null && queued >= limit) {
      return const SendQueueFull();
    }
    if (!resolved.isEveryone && _sentTo.add(resolved)) {
      _emit(link.toEvent(resolved, _clock.now, replyWait: capabilities.replyWait));
    }
    final entry = _QueuedDatagram(
      datagram: bytes,
      to: resolved,
      from: from,
      protocol: protocol,
      tag: tag,
      reportWanted: reportWanted,
      expedited: priority == SendPriority.expedited,
    );
    final injected = _takeInjectedDrop();
    if (injected != null) {
      _scheduleInjectedDrop(entry, injected);
      return const SendAccepted();
    }
    if (_active == null) {
      _start(entry);
    } else {
      (entry.expedited ? _pendingExpedited : _pendingOrdinary).add(entry);
      _incrementQueued(entry.to);
    }
    return const SendAccepted();
  }

  _InjectedDrop? _takeInjectedDrop() {
    if (_injectedDrops.isEmpty) {
      return null;
    }
    final first = _injectedDrops.first;
    if (first.remaining == 1) {
      _injectedDrops.removeAt(0);
    } else {
      _injectedDrops[0] = first.decremented();
    }
    return first;
  }

  void _scheduleInjectedDrop(_QueuedDatagram entry, _InjectedDrop spec) {
    if (spec.delay == Duration.zero) {
      _settleDropped(entry, spec.reason);
      return;
    }
    final drop = _ScheduledDrop(entry, spec.reason);
    _scheduledDrops.add(drop);
    drop.timer = _clock.schedule(spec.delay, () {
      if (_scheduledDrops.remove(drop)) {
        _settleDropped(drop.entry, drop.reason);
      }
    });
  }

  void _incrementQueued(LinkAddress address) {
    final count = (_queuedCounts[address] ?? 0) + 1;
    _queuedCounts[address] = count;
    final limit = maxQueuedPerAddress;
    if (limit != null && count >= limit && _fullAddresses.add(address)) {
      _emitCongestion(address, writable: false);
    }
  }

  void _decrementQueued(LinkAddress address) {
    final count = (_queuedCounts[address] ?? 0) - 1;
    if (count <= 0) {
      _queuedCounts.remove(address);
    } else {
      _queuedCounts[address] = count;
    }
    if (_fullAddresses.contains(address)) {
      final limit = maxQueuedPerAddress;
      if (limit == null || count < limit) {
        _fullAddresses.remove(address);
        _emitCongestion(address, writable: true);
      }
    }
  }

  void _start(_QueuedDatagram entry) {
    final link = entry.to.isEveryone ? null : _linkFor(entry.to);
    final format = link?.format ?? defaultFormat;
    final rate = link?.rateBitsPerSecond ?? defaultRateBitsPerSecond;
    final located = link?.located ?? true;
    final addressing = entry.to.isEveryone
        ? Addressing.toEveryone
        : (located ? Addressing.toThisStation : Addressing.forAddressNotYetLocated);
    final forAddress = addressing == Addressing.forAddressNotYetLocated ? LinkAddress.fromKey(entry.to.key) : null;
    final burst = _ActiveBurst(
      entry,
      format,
      rate,
      airtime,
      _nextBurst,
      link?.replyWaitTypical,
      link?.replyWaitUpper,
      addressing,
      forAddress,
    );
    _nextBurst = (_nextBurst + 1) & 0x0F;
    _active = burst;
    burst.timer = _clock.schedule(airtime, () => _complete(burst));
    final other = _peer;
    if (other != null) {
      final fromKey = LinkAddress.fromKey(entry.from.key);
      burst.receiver = other;
      burst.receiverFrom = fromKey;
      if (other.capabilities.receivingBracket) {
        burst.receiverBracket = true;
        other._emit(ReceivingEvent(from: fromKey, expectedEnd: _clock.now + airtime));
      }
    }
  }

  void _complete(_ActiveBurst burst) {
    if (!identical(_active, burst)) {
      return;
    }
    _active = null;
    final entry = burst.entry;
    entry.settled = true;
    _emit(
      TransmittedEvent(
        tag: entry.tag,
        address: entry.to,
        burst: burst.burst,
        format: burst.format,
        rateBitsPerSecond: burst.rateBitsPerSecond,
        airtime: burst.airtime,
        time: _clock.now,
        replyWaitTypical: capabilities.replyWait ? (burst.replyWaitTypical ?? Duration.zero) : Duration.zero,
        replyWaitUpper: capabilities.replyWait ? (burst.replyWaitUpper ?? Duration.zero) : Duration.zero,
      ),
    );
    final receiver = burst.receiver;
    if (receiver != null && !receiver._closed) {
      final from = burst.receiverFrom;
      final senderAddress = receiver.capabilities.senderAddress;
      receiver._emit(
        ReceivedEvent(
          datagram: Uint8List.fromList(entry.datagram),
          from: senderAddress ? from : null,
          protocol: entry.protocol,
          addressing: senderAddress ? burst.addressing : Addressing.unknown,
          forAddress: senderAddress ? burst.forAddress : null,
          qualityDb: receiver.capabilities.quality ? receiver.receiveQualityDb : null,
        ),
      );
      if (burst.receiverBracket) {
        receiver._emit(BurstFinishedEvent(from: from, decoded: true));
      }
    }
    _pumpNext();
  }

  void _pumpNext() {
    if (_closed || _active != null) {
      return;
    }
    _QueuedDatagram? next;
    if (_pendingExpedited.isNotEmpty) {
      next = _pendingExpedited.removeAt(0);
    } else if (_pendingOrdinary.isNotEmpty) {
      next = _pendingOrdinary.removeAt(0);
    }
    if (next == null) {
      return;
    }
    _decrementQueued(next.to);
    _start(next);
  }

  @override
  int cancelTag(int tag) {
    if (!capabilities.cancel) {
      return 0;
    }
    return _cancelWhere(tag: tag);
  }

  @override
  int cancelAddress(LinkAddress address) {
    if (!capabilities.cancel) {
      return 0;
    }
    return _cancelWhere(address: address);
  }

  int _cancelWhere({int? tag, LinkAddress? address}) {
    var cancelled = 0;
    bool matches(_QueuedDatagram entry) {
      if (tag != null) {
        return entry.tag == tag;
      }
      return _sameAddress(entry.to, address!);
    }

    for (final list in <List<_QueuedDatagram>>[_pendingExpedited, _pendingOrdinary]) {
      var i = 0;
      while (i < list.length) {
        final entry = list[i];
        if (!matches(entry)) {
          i++;
          continue;
        }
        list.removeAt(i);
        _decrementQueued(entry.to);
        if (!entry.settled) {
          _settleDropped(entry, DropReason.cancelled);
          cancelled++;
        }
      }
    }
    var i = 0;
    while (i < _scheduledDrops.length) {
      final drop = _scheduledDrops[i];
      if (!matches(drop.entry)) {
        i++;
        continue;
      }
      _scheduledDrops.removeAt(i);
      drop.timer?.cancel();
      if (!drop.entry.settled) {
        _settleDropped(drop.entry, DropReason.cancelled);
        cancelled++;
      }
    }
    return cancelled;
  }

  void _dropQueuedWhere(bool Function(_QueuedDatagram entry) test, DropReason reason) {
    for (final list in <List<_QueuedDatagram>>[_pendingExpedited, _pendingOrdinary]) {
      var i = 0;
      while (i < list.length) {
        final entry = list[i];
        if (!test(entry)) {
          i++;
          continue;
        }
        list.removeAt(i);
        _decrementQueued(entry.to);
        _settleDropped(entry, reason);
      }
    }
    var i = 0;
    while (i < _scheduledDrops.length) {
      final drop = _scheduledDrops[i];
      if (!test(drop.entry)) {
        i++;
        continue;
      }
      _scheduledDrops.removeAt(i);
      drop.timer?.cancel();
      _settleDropped(drop.entry, reason);
    }
  }

  void _settleDropped(_QueuedDatagram entry, DropReason reason) {
    if (entry.settled) {
      return;
    }
    entry.settled = true;
    _emit(DroppedEvent(tag: entry.tag, reason: reason));
  }

  @override
  Future<void> close() {
    final existing = _closeFuture;
    if (existing != null) {
      return existing;
    }
    return _closeFuture = _closeNow();
  }

  Future<void> _closeNow() async {
    _closed = true;
    final drops = <_QueuedDatagram>[];
    final active = _active;
    _active = null;
    if (active != null) {
      active.timer?.cancel();
      drops.add(active.entry);
      final receiver = active.receiver;
      if (receiver != null && !receiver._closed && active.receiverBracket) {
        receiver._emit(BurstFinishedEvent(from: active.receiverFrom, decoded: false));
      }
    }
    while (_pendingExpedited.isNotEmpty) {
      drops.add(_pendingExpedited.removeAt(0));
    }
    while (_pendingOrdinary.isNotEmpty) {
      drops.add(_pendingOrdinary.removeAt(0));
    }
    for (final drop in _scheduledDrops) {
      drop.timer?.cancel();
      drops.add(drop.entry);
    }
    _scheduledDrops.clear();
    _queuedCounts.clear();
    _fullAddresses.clear();
    for (final entry in drops) {
      _settleDropped(entry, DropReason.linkClosed);
    }
    await _events.close();
  }

  @override
  List<LinkStateEvent> snapshot() {
    final now = _clock.now;
    final result = <LinkStateEvent>[];
    for (final address in _sentTo) {
      result.add(_linkFor(address).toEvent(address, now, replyWait: capabilities.replyWait));
    }
    return result;
  }
}

final class _FakeLink {
  _FakeLink({
    required this.format,
    required this.rateBitsPerSecond,
    required this.recommendedRateBitsPerSecond,
    required this.datagramRoom,
    required this.knowledge,
    required this.located,
    required this.gone,
    required this.updatedAt,
    required this.burstRoom,
    this.pathState,
    this.replyWaitTypical,
    this.replyWaitUpper,
  });

  final int? format;
  final double? rateBitsPerSecond;
  final double? recommendedRateBitsPerSecond;
  final int datagramRoom;
  final LinkKnowledge knowledge;
  final bool located;
  final bool gone;
  final Duration updatedAt;
  final int burstRoom;
  final LinkPathState? pathState;
  final Duration? replyWaitTypical;
  final Duration? replyWaitUpper;

  bool sameAs(_FakeLink other) =>
      format == other.format &&
      rateBitsPerSecond == other.rateBitsPerSecond &&
      recommendedRateBitsPerSecond == other.recommendedRateBitsPerSecond &&
      datagramRoom == other.datagramRoom &&
      knowledge == other.knowledge &&
      located == other.located &&
      gone == other.gone &&
      burstRoom == other.burstRoom &&
      pathState == other.pathState &&
      replyWaitTypical == other.replyWaitTypical &&
      replyWaitUpper == other.replyWaitUpper;

  LinkStateEvent toEvent(LinkAddress address, Duration now, {required bool replyWait}) {
    final age =
        knowledge == LinkKnowledge.configured ? Duration.zero : (now >= updatedAt ? now - updatedAt : Duration.zero);
    return LinkStateEvent(
      address: address,
      located: located,
      format: format,
      rateBitsPerSecond: rateBitsPerSecond,
      recommendedRateBitsPerSecond: recommendedRateBitsPerSecond,
      datagramRoom: datagramRoom,
      knowledge: knowledge,
      age: age,
      gone: gone,
      burstRoom: burstRoom,
      pathState: pathState,
      replyWaitTypical: replyWait && located ? (replyWaitTypical ?? Duration.zero) : null,
      replyWaitUpper: replyWait && located ? (replyWaitUpper ?? Duration.zero) : null,
    );
  }
}

final class _QueuedDatagram {
  _QueuedDatagram({
    required this.datagram,
    required this.to,
    required this.from,
    required this.protocol,
    required this.tag,
    required this.reportWanted,
    required this.expedited,
  });

  final Uint8List datagram;
  final LinkAddress to;
  final LinkAddress from;
  final int protocol;
  final int tag;
  final bool reportWanted;
  final bool expedited;
  bool settled = false;
}

final class _ActiveBurst {
  _ActiveBurst(
    this.entry,
    this.format,
    this.rateBitsPerSecond,
    this.airtime,
    this.burst,
    this.replyWaitTypical,
    this.replyWaitUpper,
    this.addressing,
    this.forAddress,
  );

  final _QueuedDatagram entry;
  final int? format;
  final double rateBitsPerSecond;
  final Duration airtime;
  final int burst;
  final Duration? replyWaitTypical;
  final Duration? replyWaitUpper;
  final Addressing addressing;
  final LinkAddress? forAddress;
  ClockTimer? timer;
  FakeModem? receiver;
  LinkAddress? receiverFrom;
  bool receiverBracket = false;
}

final class _ScheduledDrop {
  _ScheduledDrop(this.entry, this.reason);

  final _QueuedDatagram entry;
  final DropReason reason;
  ClockTimer? timer;
}

final class _InjectedDrop {
  _InjectedDrop(this.remaining, this.reason, this.delay);

  final int remaining;
  final DropReason reason;
  final Duration delay;

  _InjectedDrop decremented() => _InjectedDrop(remaining - 1, reason, delay);
}
