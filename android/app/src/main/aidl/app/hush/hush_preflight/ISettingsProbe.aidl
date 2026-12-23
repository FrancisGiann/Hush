package app.hush.hush_preflight;

interface ISettingsProbe {
    String readSetting(int key) = 0;
    boolean writeBrightness(int expected, int value) = 1;
    String readControl(String kind, String target) = 2;
    boolean writeControl(String kind, String target, String expected, String value) = 3;
    boolean grantSecureSettings() = 4;
    boolean clearCachedApps() = 5;
    void destroy() = 16777114;
}
