import dev.virtualchat.android.DraftPolicy;
public class DraftPolicySmoke {
    static void check(boolean v) { if (!v) throw new AssertionError(); }
    public static void main(String[] args) {
        check(DraftPolicy.bounded(null).isEmpty());
        check(!DraftPolicy.canSpeak(" \t\n　"));
        check(DraftPolicy.canSpeak("你好，VirtualChat 123"));
        check(DraftPolicy.bounded("🌿").equals("🌿"));
        String before = "a".repeat(2999);
        check(DraftPolicy.bounded(before + "🌿").equals(before));
        check(DraftPolicy.bounded("b".repeat(3001)).length() == 3000);
        System.out.println("PASS 6 draft/policy cases");
    }
}
