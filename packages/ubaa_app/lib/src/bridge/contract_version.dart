const supportedBridgeContractVersion = 128;

bool isCurrentBridgeContractVersion(int version) =>
    version == supportedBridgeContractVersion;
