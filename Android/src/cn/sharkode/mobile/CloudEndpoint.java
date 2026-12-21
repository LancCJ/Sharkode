package cn.sharkode.mobile;

import android.content.Context;
import java.net.URI;
import java.net.URISyntaxException;
import java.util.Locale;

final class CloudEndpoint {
    static final String DEFAULT = "https://gateway.example.invalid";
    private static final String PREFS = "cloud-gateway";
    private static final String KEY = "address";

    static String get(Context context) {
        String saved = context.getSharedPreferences(PREFS, 0).getString(KEY, DEFAULT);
        try { return normalize(saved); }
        catch (IllegalArgumentException invalid) { return DEFAULT; }
    }

    static void save(Context context, String value) {
        String canonical = normalize(value);
        context.getSharedPreferences(PREFS, 0).edit().putString(KEY, canonical).apply();
    }

    static String normalize(String value) {
        String raw = value == null ? "" : value.trim();
        if (raw.isEmpty()) throw new IllegalArgumentException("请输入 HTTPS 网关地址。");
        String candidate = raw.contains("://") ? raw : "https://" + raw;
        try {
            URI uri = new URI(candidate);
            if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null || uri.getHost().isEmpty()
                    || uri.getRawUserInfo() != null || uri.getRawQuery() != null || uri.getRawFragment() != null
                    || (uri.getRawPath() != null && !uri.getRawPath().isEmpty() && !"/".equals(uri.getRawPath()))) {
                throw new IllegalArgumentException("请输入 HTTPS 域名，可包含端口；不要填写路径。");
            }
            int port = uri.getPort() < 0 ? 443 : uri.getPort();
            if (port < 1 || port > 65535) throw new IllegalArgumentException("端口范围应为 1–65535。");
            String host = uri.getHost().toLowerCase(Locale.ROOT);
            String authority = host.indexOf(':') >= 0 ? "[" + host + "]" : host;
            return "https://" + authority + (port == 443 ? "" : ":" + port);
        } catch (URISyntaxException invalid) {
            throw new IllegalArgumentException("网关地址格式无效。", invalid);
        }
    }

    static String stunAddress(String value) {
        try {
            URI uri = new URI(normalize(value));
            String host = uri.getHost();
            if (host.startsWith("[") && host.endsWith("]")) host = host.substring(1, host.length() - 1);
            String authority = host.indexOf(':') >= 0 ? "[" + host + "]" : host;
            int port = uri.getPort() < 0 ? 443 : uri.getPort();
            return "stun:" + authority + ":" + port;
        } catch (URISyntaxException invalid) {
            throw new IllegalArgumentException("网关地址格式无效。", invalid);
        }
    }

    private CloudEndpoint() {}
}
