import 'dart:typed_data';

/// The upward primitives of the data-link state machine.
enum DataLinkSignalType {
  connectIndication,
  connectConfirm,
  disconnectIndication,
  disconnectConfirm,
  dataIndication,
  unitDataIndication,
  errorIndication,
}

final class DataLinkSignal {
  const DataLinkSignal(this.type, {this.data, this.pid, this.code});

  const DataLinkSignal.connectIndication() : this(DataLinkSignalType.connectIndication);
  const DataLinkSignal.connectConfirm() : this(DataLinkSignalType.connectConfirm);
  const DataLinkSignal.disconnectIndication() : this(DataLinkSignalType.disconnectIndication);
  const DataLinkSignal.disconnectConfirm() : this(DataLinkSignalType.disconnectConfirm);
  const DataLinkSignal.error(String code) : this(DataLinkSignalType.errorIndication, code: code);

  final DataLinkSignalType type;
  final Uint8List? data;
  final int? pid;
  final String? code;

  @override
  String toString() => 'DataLinkSignal(${type.name}${code == null ? '' : ' $code'})';
}

/// Upward primitives of the management data-link machine.
enum MdlSignalType { negotiateConfirm, errorIndicate }

final class MdlSignal {
  const MdlSignal(this.type, {this.code});

  const MdlSignal.negotiateConfirm() : this(MdlSignalType.negotiateConfirm);
  const MdlSignal.error(String code) : this(MdlSignalType.errorIndicate, code: code);

  final MdlSignalType type;
  final String? code;
}
