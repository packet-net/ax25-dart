/// Shared argument validation for modems.
library;

import 'dart:typed_data';

import 'link_address.dart';

final RegExp _callsignPattern = RegExp(r'^[A-Z0-9/-]{1,16}$');

/// True when [callsign] follows the host interface callsign rules.
bool isValidCallsign(String callsign) => _callsignPattern.hasMatch(callsign);

/// Copies a datagram and checks its length and byte values.
Uint8List copyDatagram(List<int> datagram) {
  if (datagram.isEmpty || datagram.length > 65535) {
    throw ArgumentError.value(datagram.length, 'datagram', 'A datagram is 1 to 65535 bytes.');
  }
  final copy = Uint8List(datagram.length);
  for (var i = 0; i < datagram.length; i++) {
    final value = datagram[i];
    if (value < 0 || value > 255) {
      throw ArgumentError.value(value, 'datagram', 'Datagram bytes are 0 to 255.');
    }
    copy[i] = value;
  }
  return copy;
}

/// Checks the rest of a send request's arguments.
void validateSendArguments({
  required LinkAddress from,
  required int protocol,
}) {
  if (from.isEveryone) {
    throw ArgumentError.value(from, 'from', 'A datagram needs one of the host\'s own addresses to be sent from.');
  }
  if (protocol < 0 || protocol > 255) {
    throw ArgumentError.value(protocol, 'protocol', 'A protocol byte is 0 to 255.');
  }
}
