set -e
mkdir -p project/app/src/main/assets project/app/src/main/java/ir/nabard/game project/app/src/main/res/drawable
cp game.html project/app/src/main/assets/index.html
# آیکون برنامه از داخل خود بازی برداشته می‌شود
python3 -c "import re,base64; s=open('game.html',encoding='utf-8').read(); open('project/app/src/main/res/drawable/icon.jpg','wb').write(base64.b64decode(re.search(r'data:image/jpeg;base64,([A-Za-z0-9+/=]+)',s).group(1)))"
cd project

cat > settings.gradle <<'END'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "nabard"
include ":app"
END

cat > app/build.gradle <<'END'
plugins { id "com.android.application" version "8.5.2" }
android {
    namespace "ir.nabard.game"
    compileSdk 34
    defaultConfig {
        applicationId "ir.nabard.game"
        minSdk 24
        targetSdk 34
        versionCode 5
        versionName "2.2"
    }
}
END

cat > app/src/main/AndroidManifest.xml <<'END'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
    <application android:label="نبرد" android:icon="@drawable/icon" android:theme="@android:style/Theme.NoTitleBar.Fullscreen">
        <activity android:name=".MainActivity" android:exported="true"
            android:screenOrientation="sensorLandscape"
            android:configChanges="orientation|screenSize|keyboardHidden">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
END

cat > app/src/main/java/ir/nabard/game/MainActivity.java <<'END'
package ir.nabard.game;

import android.app.Activity;
import android.content.Context;
import android.content.SharedPreferences;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.wifi.WifiManager;
import android.os.Bundle;
import android.view.View;
import android.view.WindowManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebView;
import java.io.*;
import java.net.*;
import java.util.*;
import java.util.concurrent.*;
import org.json.JSONObject;

public class MainActivity extends Activity {
    private static final int PORT = 47821;
    private WebView web;
    private volatile ServerSocket server;
    private volatile Socket socket;
    private volatile PrintWriter out;
    private volatile int session = 0;
    private final ExecutorService sender = Executors.newSingleThreadExecutor();

    private void emit(final int id, final String type, final String data) {
        runOnUiThread(() -> {
            if (id == session) web.evaluateJavascript("netEvent(" + JSONObject.quote(type) + "," + JSONObject.quote(data) + ")", null);
        });
    }

    private void closeNet() {
        session++;
        out = null;
        try { if (socket != null) socket.close(); } catch (IOException e) { }
        try { if (server != null) server.close(); } catch (IOException e) { }
        socket = null;
        server = null;
    }

    private void talk(int id, Socket s) throws IOException {
        s.setTcpNoDelay(true);
        socket = s;
        out = new PrintWriter(new BufferedWriter(new OutputStreamWriter(s.getOutputStream(), "UTF-8")), true);
        BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream(), "UTF-8"));
        emit(id, "open", "");
        String line;
        while (id == session && (line = in.readLine()) != null) emit(id, "msg", line);
        emit(id, "closed", "");
    }

    public class Bridge {
        private SharedPreferences prefs() { return getSharedPreferences("game", MODE_PRIVATE); }
        @JavascriptInterface public String get(String key) { return prefs().getString(key, ""); }
        @JavascriptInterface public void set(String key, String value) { prefs().edit().putString(key, value).apply(); }

        @JavascriptInterface public void host() {
            sender.execute(() -> { // به ترتیب، بعد از بستن ارتباط قبلی
      closeNet();
                final int id = session;
                new Thread(() -> {
                    try {
                        ServerSocket ss = new ServerSocket();
                        ss.setReuseAddress(true);
                        ss.bind(new InetSocketAddress(PORT));
                        server = ss;
                        talk(id, ss.accept());
                    } catch (Exception e) { emit(id, "error", ""); }
                }).start();
    });
        }

        @JavascriptInterface public void join(final String ip) {
            sender.execute(() -> { // به ترتیب، بعد از بستن ارتباط قبلی
      closeNet();
                final int id = session;
                new Thread(() -> {
                    try {
                        Socket s = new Socket();
                        ConnectivityManager cm = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
                        for (Network n : cm.getAllNetworks()) {
                            NetworkCapabilities c = cm.getNetworkCapabilities(n);
                            if (c != null && c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) { n.bindSocket(s); break; }
                        }
                        s.connect(new InetSocketAddress(ip, PORT), 6000);
                        talk(id, s);
                    } catch (Exception e) { emit(id, "error", ""); }
                }).start();
    });
        }

        @JavascriptInterface public void send(final String message) {
            final PrintWriter w = out;
            if (w != null) sender.execute(() -> w.println(message));
        }

        @JavascriptInterface public void close() {
            sender.execute(() -> closeNet());
        }

        @JavascriptInterface public String gateway() {
            WifiManager wm = (WifiManager) getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            int g = wm.getDhcpInfo().gateway;
            return g == 0 ? "" : (g & 255) + "." + ((g >> 8) & 255) + "." + ((g >> 16) & 255) + "." + ((g >> 24) & 255);
        }

        @JavascriptInterface public String myIp() {
            StringBuilder list = new StringBuilder();
            try {
                for (NetworkInterface n : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                    if (!n.isUp() || !(n.getName().startsWith("wlan") || n.getName().startsWith("ap") || n.getName().startsWith("swlan"))) continue;
                    for (InetAddress a : Collections.list(n.getInetAddresses()))
                        if (a instanceof Inet4Address) list.append(a.getHostAddress()).append(' ');
                }
            } catch (Exception e) { }
            return list.toString().trim();
        }
    }

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        web = new WebView(this);
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setMediaPlaybackRequiresUserGesture(false);
        web.getSettings().setTextZoom(100);
        web.addJavascriptInterface(new Bridge(), "Native");
        setContentView(web);
        web.loadUrl("file:///android_asset/index.html");
    }

    @Override
    public void onBackPressed() {
        web.evaluateJavascript("goBack()", handled -> { if (!"true".equals(handled)) finish(); });
    }

    @Override
    protected void onPause() {
        super.onPause();
        web.evaluateJavascript("netEvent('pause')", null);
    }

    @Override
    protected void onResume() {
        super.onResume();
        web.evaluateJavascript("typeof netEvent === 'function' && netEvent('resume')", null);
    }

    @Override
    protected void onDestroy() {
        closeNet();
        super.onDestroy();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) getWindow().getDecorView().setSystemUiVisibility(
            View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
            | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY);
    }
}
END
