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
        versionCode 6
        versionName "3.0"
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
    private volatile int session = 0;
    private final ExecutorService control = Executors.newSingleThreadExecutor();
    private final Map<Integer, Peer> peers = new ConcurrentHashMap<>();

    private static class Peer {
        final Socket socket;
        final PrintWriter out;
        final ExecutorService sender = Executors.newSingleThreadExecutor();
        Peer(Socket s) throws IOException {
            socket = s;
            out = new PrintWriter(new BufferedWriter(new OutputStreamWriter(s.getOutputStream(), "UTF-8")), true);
        }
        void send(final String m) { if (!sender.isShutdown()) sender.execute(() -> out.println(m)); }
        void close() { sender.shutdown(); try { sender.awaitTermination(200, TimeUnit.MILLISECONDS); } catch (InterruptedException e) { } try { socket.close(); } catch (IOException e) { } }
    }

    private void emit(final int id, final String type, final String data, final int from) {
        runOnUiThread(() -> {
            if (id == session) web.evaluateJavascript("netEvent(" + JSONObject.quote(type) + "," + JSONObject.quote(data) + "," + from + ")", null);
        });
    }

    private void closeNet() {
        session++;
        for (Peer p : peers.values()) {
            p.close();
        }
        peers.clear();
        try { if (server != null) server.close(); } catch (IOException e) { }
        server = null;
    }

    private void talk(int id, Socket s, int number) {
        Peer p = null;
        try {
            s.setTcpNoDelay(true);
            p = new Peer(s);
            peers.put(number, p);
            BufferedReader in = new BufferedReader(new InputStreamReader(s.getInputStream(), "UTF-8"));
            emit(id, "open", "", number);
            String line;
            while (id == session && (line = in.readLine()) != null) emit(id, "msg", line, number);
        } catch (IOException e) { }
        if (p != null) p.close();
        if (id == session) { peers.remove(number); emit(id, "closed", "", number); }
    }

    public class Bridge {
        private SharedPreferences prefs() { return getSharedPreferences("game", MODE_PRIVATE); }
        @JavascriptInterface public String get(String key) { return prefs().getString(key, ""); }
        @JavascriptInterface public void set(String key, String value) { prefs().edit().putString(key, value).apply(); }

            @JavascriptInterface public void host() {
            control.execute(() -> {
                closeNet();
                final int id = session;
                new Thread(() -> {
                    try {
                        ServerSocket ss = new ServerSocket();
                        ss.setReuseAddress(true);
                        ss.bind(new InetSocketAddress(PORT));
                        server = ss;
                        int next = 1;
                        while (id == session) {
                            final Socket s = ss.accept();
                            if (peers.size() >= 9) { s.close(); continue; }
                            final int number = next++;
                            new Thread(() -> talk(id, s, number)).start();
                        }
                    } catch (Exception e) { emit(id, "error", "", 0); }
                }).start();
            });
        }

        @JavascriptInterface public void join(final String ip) {
            control.execute(() -> {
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
                        talk(id, s, 0);
                    } catch (Exception e) { emit(id, "error", "", 0); }
                }).start();
            });
        }

        @JavascriptInterface public void send(String message) { for (Peer p : peers.values()) p.send(message); }

        @JavascriptInterface public void sendTo(int number, String message) {
            Peer p = peers.get(number);
            if (p != null) p.send(message);
        }

        @JavascriptInterface public void sendExcept(int number, String message) {
            for (Map.Entry<Integer, Peer> e : peers.entrySet()) if (e.getKey() != number) e.getValue().send(message);
        }

        @JavascriptInterface public void close() { control.execute(() -> closeNet()); }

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
