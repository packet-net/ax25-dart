/// Protocol Identifier values from AX.25 2.2 section 3.4, Figure 3.2.
abstract final class Ax25Pid {
  /// No Layer 3 protocol (0xF0).
  static const int noLayer3 = 0xf0;

  /// NET/ROM (0xCF).
  static const int netRom = 0xcf;

  /// Segmentation fragment (0x08).
  static const int segmented = 0x08;

  /// ISO 8208 / CCITT X.25 PLP (0x01).
  static const int x25Plp = 0x01;

  /// Compressed TCP/IP, RFC 1144 (0x06).
  static const int compressedTcpIp = 0x06;

  /// Uncompressed TCP/IP, RFC 1144 (0x07).
  static const int uncompressedTcpIp = 0x07;

  /// TEXNET datagram protocol (0xC3).
  static const int texnet = 0xc3;

  /// Link Quality Protocol (0xC4).
  static const int linkQuality = 0xc4;

  /// Appletalk (0xCA).
  static const int appletalk = 0xca;

  /// Appletalk ARP (0xCB).
  static const int appletalkArp = 0xcb;

  /// ARPA Internet Protocol (0xCC).
  static const int ip = 0xcc;

  /// ARPA Address Resolution Protocol (0xCD).
  static const int arp = 0xcd;

  /// FlexNet (0xCE).
  static const int flexnet = 0xce;

  /// Escape character, next octet carries more Layer 3 protocol information
  /// (0xFF).
  static const int escape = 0xff;

  /// A short name for a PID, as a monitor would print it.
  static String name(int pid) => switch (pid) {
        noLayer3 => 'no layer 3',
        netRom => 'NET/ROM',
        segmented => 'segment',
        x25Plp => 'X.25 PLP',
        compressedTcpIp => 'TCP/IP (compressed)',
        uncompressedTcpIp => 'TCP/IP',
        texnet => 'TEXNET',
        linkQuality => 'link quality',
        appletalk => 'AppleTalk',
        appletalkArp => 'AppleTalk ARP',
        ip => 'IP',
        arp => 'ARP',
        flexnet => 'FlexNet',
        escape => 'escape',
        _ when (pid & 0x30) == 0x10 || (pid & 0x30) == 0x20 =>
          'layer 3 (0x${pid.toRadixString(16).padLeft(2, '0').toUpperCase()})',
        _ => '0x${pid.toRadixString(16).padLeft(2, '0').toUpperCase()}',
      };
}
