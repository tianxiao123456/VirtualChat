package dev.virtualchat.android;

/** Shared by the editor, persistence and playback. Never truncate inside a surrogate pair. */
public final class DraftPolicy {
    public static final int MAX_UNITS = 3000;
    private DraftPolicy() {}
    public static String bounded(String value) {
        if (value == null) return "";
        int end = Math.min(value.length(), MAX_UNITS);
        if (end > 0 && Character.isHighSurrogate(value.charAt(end - 1))) end--;
        return value.substring(0, end);
    }
    public static boolean canSpeak(String value) {
        return bounded(value).codePoints().anyMatch(c -> !Character.isWhitespace(c) && !Character.isSpaceChar(c));
    }
}
