// SDK 路径只读取 OHOS Flutter 生成的 ohos/local.properties，不调用 Python、不缓存配置。
// 链路：.env → just flutter-ohos pub get → local.properties → Cargokit CMake 参数。
const fs = require('node:fs');
const path = require('node:path');

const PREPARE = '请在 apps/ubaa_ohos 运行 just flutter-ohos pub get --enforce-lockfile 后重新构建';

function readLocalProperties(ohosDir) {
    const file = path.join(ohosDir, 'local.properties');
    let text;
    try { text = fs.readFileSync(file, 'utf8'); }
    catch { throw new Error(`缺少 ohos/local.properties。${PREPARE}`); }
    const values = {};
    for (const line of text.split(/\r?\n/)) {
        const match = /^\s*([^#!=\s][^=]*?)\s*=\s*(.*?)\s*$/.exec(line);
        if (match) values[match[1]] = match[2];
    }
    return values;
}

function normalizePath(value) {
    return value.replaceAll('\\\\', '/').replaceAll('\\', '/');
}

function resolveToolchain(ohosDir, hostPlatform = process.platform) {
    const properties = readLocalProperties(ohosDir);
    const flutterRoot = normalizePath(properties['flutter.sdk'] ?? '');
    const hmosSdk = normalizePath(properties['hwsdk.dir'] ?? '');
    for (const [key, value] of [['flutter.sdk', flutterRoot], ['hwsdk.dir', hmosSdk]]) {
        if (!value) throw new Error(`ohos/local.properties 缺少 ${key}。${PREPARE}`);
        // Flutter 在 Windows 上会把 local.properties 写成转义反斜杠；归一化后仍拒绝空白和 CMake 分隔符。
        if (!path.isAbsolute(value) || /[\s\0;"]/.test(value)) {
            throw new Error(`ohos/local.properties 的 ${key} 必须是不含空白或分隔符的绝对路径`);
        }
    }
    const config = { flutterRoot, nativeSdkRoot: path.join(hmosSdk, 'default/openharmony/native').replaceAll('\\', '/') };
    for (const [root, file, executable] of [
        [config.flutterRoot, 'bin/flutter', true],
        [config.flutterRoot, `bin/cache/dart-sdk/bin/dart${hostPlatform === 'win32' ? '.exe' : ''}`, true],
        [config.nativeSdkRoot, `llvm/bin/clang${hostPlatform === 'win32' ? '.exe' : ''}`, true],
        [config.nativeSdkRoot, 'build/cmake/ohos.toolchain.cmake', false],
    ]) {
        try {
            const target = path.join(root, file);
            if (!fs.statSync(target).isFile()) throw new Error();
            fs.accessSync(target, executable ? fs.constants.X_OK : fs.constants.R_OK);
        } catch { throw new Error(`OHOS 工具链缺少可用的 ${file}。${PREPARE}`); }
    }
    return config;
}

function requireDependencies(appRoot) {
    if (!fs.existsSync(path.join(appRoot, '.dart_tool/package_config.json'))) {
        throw new Error(`缺少 Flutter OH 依赖配置。${PREPARE}`);
    }
}

function nativeArguments(config) {
    return [`-DCARGOKIT_FLUTTER_ROOT:PATH=${config.flutterRoot}`,
        `-DCARGOKIT_OHOS_SDK_HOME:PATH=${config.nativeSdkRoot}`];
}

// 本机签名材料只在内存中注入，不写入受 Git 跟踪的 build-profile.json5。
// Debug 未配置时清空签名，供模拟器无签名运行；其他模式缺配置直接失败。
function applySigning(profile, mode, local) {
    if (!local) return profile;
    const signing = local[mode];
    if (!signing && mode !== 'debug') {
        throw new Error('签名配置缺少当前构建模式，请检查 .env 或 IDE 本机签名配置');
    }
    profile.app.signingConfigs = signing ? [signing] : [];
    for (const product of profile.app.products ?? []) {
        if (signing) product.signingConfig = signing.name;
        else delete product.signingConfig;
    }
    return profile;
}

function readLocalSigning(repoRoot, environment = process.env) {
    const fields = { storeFile: 'STORE_FILE', storePassword: 'STORE_PASSWORD', keyAlias: 'KEY_ALIAS',
        keyPassword: 'KEY_PASSWORD', certpath: 'CERT_FILE', profile: 'PROFILE_FILE' };
    const local = {};
    let configured = false;
    for (const [mode, prefix] of [['release', 'OHOS_'], ['debug', 'OHOS_DEBUG_']]) {
        const material = {};
        const keys = [...Object.values(fields), 'SIGN_ALG'].map(field => prefix + field);
        if (!keys.some(key => Object.hasOwn(environment, key))) continue;
        configured = true;
        if (!keys.some(key => environment[key])) continue;
        for (const [field, suffix] of Object.entries(fields)) {
            const value = environment[prefix + suffix];
            if (!value) throw new Error(`签名配置缺少 ${prefix + suffix}`);
            material[field] = value;
        }
        material.signAlg = environment[prefix + 'SIGN_ALG'] || 'SHA256withECDSA';
        local[mode] = { name: 'default', type: 'HarmonyOS', material };
    }
    if (configured) return local;
    const file = path.join(repoRoot, '.sign/ohos/hvigor-signing.json');
    return fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : null;
}

module.exports = { readLocalProperties, resolveToolchain, requireDependencies, nativeArguments,
    applySigning, readLocalSigning };
