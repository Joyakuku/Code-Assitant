package io.github.try2love.code_assistant;

import java.net.URI;
import java.net.URISyntaxException;
import java.util.regex.Pattern;

// Only for a user-tapped web link. Node login has a separate, fixed authority.
final class BrowserUrl {
    private static final Pattern UNSAFE_ESCAPE = Pattern.compile(
        "%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)", Pattern.CASE_INSENSITIVE);

    static boolean allowed(String raw) {
        if (raw == null || raw.length() > 8192 || UNSAFE_ESCAPE.matcher(raw).find()) return false;
        try {
            URI uri = new URI(raw).parseServerAuthority();
            String authority = uri.getRawAuthority();
            return ("https".equals(uri.getScheme()) || "http".equals(uri.getScheme()))
                && uri.getHost() != null && uri.getHost().length() <= 253
                && authority != null && !authority.contains("%") && !authority.endsWith(":")
                && uri.getRawUserInfo() == null && uri.getPort() != 0 && uri.getPort() <= 65535
                && raw.equals(uri.toASCIIString());
        } catch (URISyntaxException invalid) {
            return false;
        }
    }
}
