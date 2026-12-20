import '../constants/app_constants.dart';

class ServerInfo {
  final String displayName;
  final String address;
  final String apiPort;
  final String tcpPort;
  final bool useHttps;
  final bool tryWss;
  final bool autoDetectTcpPort;

  ServerInfo({
    required this.displayName,
    required this.address,
    required this.apiPort,
    required this.tcpPort,
    this.useHttps = false,
    this.tryWss = AppConstants.defaultTryWss,
    this.autoDetectTcpPort = AppConstants.defaultAutoDetectTcpPort,
  });

  Map<String, dynamic> toJson() => {
    'displayName': displayName,
    'address': address,
    'apiPort': apiPort,
    'tcpPort': tcpPort,
    'useHttps': useHttps,
    'tryWss': tryWss,
    'autoDetectTcpPort': autoDetectTcpPort,
  };

  factory ServerInfo.fromJson(Map<String, dynamic> json) => ServerInfo(
    displayName: json['displayName'] ?? '',
    address: json['address'] ?? '',
    apiPort: json['apiPort'] ?? '',
    tcpPort: json['tcpPort'] ?? '',
    useHttps: json['useHttps'] as bool? ?? false,
    tryWss: json['tryWss'] as bool? ?? AppConstants.defaultTryWss,
    autoDetectTcpPort:
        json['autoDetectTcpPort'] as bool? ??
        AppConstants.defaultAutoDetectTcpPort,
  );

  ServerInfo copyWith({
    String? displayName,
    String? address,
    String? apiPort,
    String? tcpPort,
    bool? useHttps,
    bool? tryWss,
    bool? autoDetectTcpPort,
  }) => ServerInfo(
    displayName: displayName ?? this.displayName,
    address: address ?? this.address,
    apiPort: apiPort ?? this.apiPort,
    tcpPort: tcpPort ?? this.tcpPort,
    useHttps: useHttps ?? this.useHttps,
    tryWss: tryWss ?? this.tryWss,
    autoDetectTcpPort: autoDetectTcpPort ?? this.autoDetectTcpPort,
  );
}
