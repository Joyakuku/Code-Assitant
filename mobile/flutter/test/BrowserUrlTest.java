package io.github.try2love.code_assistant;

public final class BrowserUrlTest {
    public static void main(String[] args) {
        for (String value : new String[]{
            "https://www.example.org", "http://127.0.0.1:8080/test",
            "https://example.org/wiki/Code_(App)?lang=%E4%B8%AD#part",
            "https://[2001:db8::1]/v1?q=abc%20def"
        }) assert BrowserUrl.allowed(value) : value;
        for (String value : new String[]{
            null, "www.example.org", "//example.org", "ftp://example.org",
            "javascript:alert(1)", "file:///tmp/a", "content://example.org/",
            "intent://example.org/#Intent;scheme=https;end", "https://",
            "https:///path", "https://example.org@example.net",
            "https://@example.org", "https://user:pass@example.org/",
            "https://example.org%2F@example.net", "https://example.org\\@example.net",
            "https://example.org:0", "https://example.org:65536", "https://example.org:",
            "https://example.org/%0A", "https://example.org/\n", "http://bad host/",
            "https://example.org/" + "x".repeat(8192)
        }) assert !BrowserUrl.allowed(value) : value;
        System.out.println("Browser URI checks passed");
    }
}
