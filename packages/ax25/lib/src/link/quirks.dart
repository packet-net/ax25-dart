/// Per-link toggles for documented deviations from the SDL figures.
///
/// The defaults match the TypeScript runtime's default profile: spec-correct
/// behaviour where a figure is a confirmed defect. Set [strictlyFaithful] to
/// run the tables as drawn for conformance study. This is the hook for
/// per-session compatibility profiles the session layer will expose later.
final class Ax25SessionQuirks {
  const Ax25SessionQuirks({
    this.ax25Spec9AckProgressResetsRc = true,
    this.ax25Spec13ClampSrejWindowToHalfModulus = true,
    this.ax25Spec41KarnSrtSampling = true,
    this.ax25Spec42SrejTargetsGap = true,
    this.ax25Spec43DlFlowOffEntersBusy = true,
    this.ax25Spec44Mod128ConnectRoutesToV22 = true,
    this.ax25Spec45FrmrFallbackReestablishesV20 = true,
    this.ax25Spec48DmRejectionDegradesToV20 = true,
    this.ax25Spec50RepeatedConnectSabmReacknowledged = true,
    this.ax25Spec114RepeatedConnectUaIgnored = true,
    this.ax25Spec114UnexpectedUaIgnored = true,
    this.srejCommandIgnored = true,
    this.segmentFirstCarriesL3Pid = true,
  });

  static const Ax25SessionQuirks defaults = Ax25SessionQuirks();
  static const Ax25SessionQuirks strictlyFaithful = Ax25SessionQuirks(
    ax25Spec9AckProgressResetsRc: false,
    ax25Spec13ClampSrejWindowToHalfModulus: false,
    ax25Spec41KarnSrtSampling: false,
    ax25Spec42SrejTargetsGap: false,
    ax25Spec43DlFlowOffEntersBusy: false,
    ax25Spec44Mod128ConnectRoutesToV22: false,
    ax25Spec45FrmrFallbackReestablishesV20: false,
    ax25Spec48DmRejectionDegradesToV20: false,
    ax25Spec50RepeatedConnectSabmReacknowledged: false,
    ax25Spec114RepeatedConnectUaIgnored: false,
    ax25Spec114UnexpectedUaIgnored: false,
    srejCommandIgnored: false,
    segmentFirstCarriesL3Pid: false,
  );

  final bool ax25Spec9AckProgressResetsRc;
  final bool ax25Spec13ClampSrejWindowToHalfModulus;
  final bool ax25Spec41KarnSrtSampling;
  final bool ax25Spec42SrejTargetsGap;
  final bool ax25Spec43DlFlowOffEntersBusy;
  final bool ax25Spec44Mod128ConnectRoutesToV22;
  final bool ax25Spec45FrmrFallbackReestablishesV20;
  final bool ax25Spec48DmRejectionDegradesToV20;
  final bool ax25Spec50RepeatedConnectSabmReacknowledged;
  final bool ax25Spec114RepeatedConnectUaIgnored;
  final bool ax25Spec114UnexpectedUaIgnored;
  final bool srejCommandIgnored;
  final bool segmentFirstCarriesL3Pid;

  Ax25SessionQuirks copyWith({
    bool? ax25Spec9AckProgressResetsRc,
    bool? ax25Spec13ClampSrejWindowToHalfModulus,
    bool? ax25Spec41KarnSrtSampling,
    bool? ax25Spec42SrejTargetsGap,
    bool? ax25Spec43DlFlowOffEntersBusy,
    bool? ax25Spec44Mod128ConnectRoutesToV22,
    bool? ax25Spec45FrmrFallbackReestablishesV20,
    bool? ax25Spec48DmRejectionDegradesToV20,
    bool? ax25Spec50RepeatedConnectSabmReacknowledged,
    bool? ax25Spec114RepeatedConnectUaIgnored,
    bool? ax25Spec114UnexpectedUaIgnored,
    bool? srejCommandIgnored,
    bool? segmentFirstCarriesL3Pid,
  }) =>
      Ax25SessionQuirks(
        ax25Spec9AckProgressResetsRc: ax25Spec9AckProgressResetsRc ?? this.ax25Spec9AckProgressResetsRc,
        ax25Spec13ClampSrejWindowToHalfModulus:
            ax25Spec13ClampSrejWindowToHalfModulus ?? this.ax25Spec13ClampSrejWindowToHalfModulus,
        ax25Spec41KarnSrtSampling: ax25Spec41KarnSrtSampling ?? this.ax25Spec41KarnSrtSampling,
        ax25Spec42SrejTargetsGap: ax25Spec42SrejTargetsGap ?? this.ax25Spec42SrejTargetsGap,
        ax25Spec43DlFlowOffEntersBusy: ax25Spec43DlFlowOffEntersBusy ?? this.ax25Spec43DlFlowOffEntersBusy,
        ax25Spec44Mod128ConnectRoutesToV22:
            ax25Spec44Mod128ConnectRoutesToV22 ?? this.ax25Spec44Mod128ConnectRoutesToV22,
        ax25Spec45FrmrFallbackReestablishesV20:
            ax25Spec45FrmrFallbackReestablishesV20 ?? this.ax25Spec45FrmrFallbackReestablishesV20,
        ax25Spec48DmRejectionDegradesToV20:
            ax25Spec48DmRejectionDegradesToV20 ?? this.ax25Spec48DmRejectionDegradesToV20,
        ax25Spec50RepeatedConnectSabmReacknowledged:
            ax25Spec50RepeatedConnectSabmReacknowledged ?? this.ax25Spec50RepeatedConnectSabmReacknowledged,
        ax25Spec114RepeatedConnectUaIgnored:
            ax25Spec114RepeatedConnectUaIgnored ?? this.ax25Spec114RepeatedConnectUaIgnored,
        ax25Spec114UnexpectedUaIgnored: ax25Spec114UnexpectedUaIgnored ?? this.ax25Spec114UnexpectedUaIgnored,
        srejCommandIgnored: srejCommandIgnored ?? this.srejCommandIgnored,
        segmentFirstCarriesL3Pid: segmentFirstCarriesL3Pid ?? this.segmentFirstCarriesL3Pid,
      );
}
