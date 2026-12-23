package app.hush.hush_preflight;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;

/** Short-lived Shizuku service. Every executable, operation and argument is allowlisted. */
public final class SettingsProbe extends ISettingsProbe.Stub {
    public SettingsProbe() {}

    private static void shellOnly() {
        if (android.os.Process.myUid() != 2000) throw new SecurityException("Shell Shizuku required");
    }

    @Override public String readSetting(int key) {
        shellOnly();
        switch (key) {
            case 0: return systemGet("screen_brightness");
            case 1: return systemGet("screen_brightness_mode");
            default: throw new IllegalArgumentException("Unknown setting");
        }
    }

    @Override public boolean writeBrightness(int expected, int value) {
        shellOnly();
        if (expected < 10 || expected > 246 || value < 10 || value > 246
                || Math.abs(expected - value) != 1) {
            throw new IllegalArgumentException("Unsupported brightness change");
        }
        return writeControl("brightness", "", Integer.toString(expected), Integer.toString(value));
    }

    private static String slot(String target) {
        if (!target.matches("[0-7]")) throw new IllegalArgumentException("Invalid SIM slot");
        return target;
    }

    private static String app(String target, boolean verifyUserApp) {
        if (!target.matches("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+")
                || target.length() > 255 || target.equals("app.hush.hush_preflight")) {
            throw new IllegalArgumentException("Invalid app");
        }
        if (verifyUserApp && !run("/system/bin/pm", "list", "packages", "-3", target)
                .equals("package:" + target)) {
            throw new IllegalArgumentException("Installed user app required");
        }
        return target;
    }

    private static String systemGet(String key) {
        return run("/system/bin/settings", "get", "system", key);
    }

    private static boolean number(String value, double min, double max) {
        try {
            double n = Double.parseDouble(value);
            return Double.isFinite(n) && n >= min && n <= max && value.matches("[0-9]+(\\.[0-9]+)?");
        } catch (RuntimeException e) { return false; }
    }

    private static String networkMask(String names) {
        String[] known = {"GPRS", "EDGE", "UMTS", "CDMA", "CDMA - EvDo rev. 0",
                "CDMA - EvDo rev. A", "CDMA - 1xRTT", "HSDPA", "HSUPA", "HSPA",
                "iDEN", "CDMA - EvDo rev. B", "LTE", "CDMA - eHRPD", "HSPA+",
                "GSM", "TD_SCDMA", "IWLAN", "LTE_CA", "NR"};
        long mask = 0;
        for (String name : names.split("[|]", -1)) {
            int index = -1;
            for (int i = 0; i < known.length; i++) if (known[i].equals(name)) { index = i; break; }
            if (index < 0) throw new IllegalStateException("Unknown network type");
            // AOSP maps LTE_CA to the LTE bit.
            mask |= 1L << (index == 18 ? 12 : index);
        }
        if (mask == 0) throw new IllegalStateException("Empty network mask");
        return Long.toBinaryString(mask);
    }

    @Override public String readControl(String kind, String target) {
        shellOnly();
        switch (kind) {
            case "brightnessMode": return systemGet("screen_brightness_mode");
            case "brightness":
                if (!"0".equals(systemGet("screen_brightness_mode"))) throw new IllegalStateException("Automatic brightness");
                return systemGet("screen_brightness");
            case "minRate": return systemGet("min_refresh_rate");
            case "peakRate": return systemGet("peak_refresh_rate");
            case "network": return networkMask(run("/system/bin/cmd", "phone", "get-allowed-network-types-for-users", "-s", slot(target)));
            case "bucket": return run("/system/bin/am", "get-standby-bucket", app(target, false));
            case "appops": {
                String result = run("/system/bin/cmd", "appops", "get", app(target, false), "RUN_IN_BACKGROUND");
                if (result.equals("No operations.")) return "default";
                java.util.regex.Matcher match = java.util.regex.Pattern
                        .compile("RUN_IN_BACKGROUND: (allow|ignore|deny|default|foreground|errored)\\b").matcher(result);
                if (!match.find()) throw new IllegalStateException("App operation unavailable");
                return match.group(1);
            }
            case "power": return run("/system/bin/settings", "get", "global", "low_power");
            case "data": {
                String result = run("/system/bin/cmd", "netpolicy", "get", "restrict-background");
                if (result.endsWith("enabled")) return "1";
                if (result.endsWith("disabled")) return "0";
                throw new IllegalStateException("Data saver unavailable");
            }
            default: throw new IllegalArgumentException("Unknown control");
        }
    }

    private static void putSystem(String key, String value) {
        if (value.equals("null")) run("/system/bin/settings", "delete", "system", key);
        else run("/system/bin/settings", "put", "system", key, value);
    }

    private static boolean rateValue(String value) {
        return "null".equals(value) || number(value, 0, 0) || number(value, 30, 240);
    }

    @Override public boolean writeControl(String kind, String target, String expected, String value) {
        shellOnly();
        if (expected == null || value == null || !expected.equals(readControl(kind, target))) return false;
        switch (kind) {
            case "brightness":
                if (!number(value, 10, 246) || !number(expected, 10, 246)
                        || !value.matches("[0-9]+")) throw new IllegalArgumentException("Invalid brightness");
                putSystem("screen_brightness", value);
                break;
            case "minRate":
            case "peakRate":
                if (!rateValue(expected) || !rateValue(value))
                    throw new IllegalArgumentException("Invalid refresh rate");
                putSystem(kind.equals("minRate") ? "min_refresh_rate" : "peak_refresh_rate", value);
                break;
            case "network":
                if (!expected.matches("[01]{1,62}") || !value.matches("[01]{1,62}")
                        || Long.parseLong(value, 2) == 0) throw new IllegalArgumentException("Invalid network mask");
                run("/system/bin/cmd", "phone", "set-allowed-network-types-for-users", "-s", slot(target), value);
                break;
            case "bucket":
                if (!value.matches("10|20|30|40|45|50")) throw new IllegalArgumentException("Invalid bucket");
                run("/system/bin/am", "set-standby-bucket", app(target, true), value);
                break;
            case "appops":
                if (!value.matches("allow|ignore|deny|default|foreground|errored"))
                    throw new IllegalArgumentException("Invalid app operation");
                run("/system/bin/cmd", "appops", "set", app(target, true), "RUN_IN_BACKGROUND", value);
                break;
            case "power":
                if (!value.matches("[01]")) throw new IllegalArgumentException("Invalid power state");
                run("/system/bin/cmd", "power", "set-mode", value);
                break;
            case "data":
                if (!value.matches("[01]")) throw new IllegalArgumentException("Invalid data state");
                run("/system/bin/cmd", "netpolicy", "set", "restrict-background", value.equals("1") ? "true" : "false");
                break;
            default: throw new IllegalArgumentException("Unknown control");
        }
        return value.equals(readControl(kind, target));
    }

    @Override public boolean grantSecureSettings() {
        shellOnly();
        run("/system/bin/pm", "grant", "app.hush.hush_preflight", "android.permission.WRITE_SECURE_SETTINGS");
        return true;
    }

    @Override public boolean clearCachedApps() {
        shellOnly();
        run("/system/bin/am", "kill-all");
        return true;
    }

    private static String run(String... command) {
        Process process = null;
        try {
            process = new ProcessBuilder(command).redirectErrorStream(true).start();
            if (!process.waitFor(3, TimeUnit.SECONDS) || process.exitValue() != 0)
                throw new IllegalStateException("Control unavailable");
            StringBuilder output = new StringBuilder();
            try (BufferedReader reader = new BufferedReader(new InputStreamReader(
                    process.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) {
                    if (output.length() + line.length() > 8192) throw new IllegalStateException("Output too large");
                    if (output.length() != 0) output.append('\n');
                    output.append(line.trim());
                }
            }
            return output.toString().trim();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("Control interrupted", e);
        } catch (java.io.IOException e) {
            throw new IllegalStateException("Control unavailable", e);
        } finally {
            if (process != null && process.isAlive()) process.destroyForcibly();
        }
    }

    @Override public void destroy() { System.exit(0); }
}
