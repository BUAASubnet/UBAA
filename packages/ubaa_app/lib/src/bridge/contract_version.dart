const supportedBridgeContractVersion = 160;

bool isCurrentBridgeContractVersion(int version) =>
    version == supportedBridgeContractVersion;
