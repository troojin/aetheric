package com.aetheric.bridge;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.AlertDialog;
import android.app.Application;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.RenderEffect;
import android.graphics.Shader;
import android.os.Build;
import android.view.PixelCopy;
import android.view.SurfaceView;
import android.widget.ImageView;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Base64;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.webkit.ConsoleMessage;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.Toast;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;
import java.util.Map;

import org.json.JSONObject;

public class AethericBridge {
    public static boolean sInstalled;
    static Overlay sOverlay;
    static boolean sVisible = false;
    static boolean sGuards;
    static int sStarted;
    static byte[] sIcon;
    static byte[] sHtml;
    static String sUa = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36";
    static final Handler UI = new Handler(Looper.getMainLooper());

    static native void nativeExecute(String s);
    static native void nativeOnSetting(String k, boolean v);
    static native void nativeSetFpsCap(int fps);
    static native void nativeAppendLog(String s);
    static native void nativeOnSendCrash(String s);
    static native void nativeRecordJavaCrash(String s);
    static native void nativeSetForeground(boolean b);
    static native void nativeHeartbeatAck();
    static native void nativeOnAppForeground();

    static final String SHIM =
        "(function(){var N=window.AethericNative;var q={},n=1,of=window.fetch;"
        + "window.__AETHERIC_DEVICE_ID__=N.deviceId();"
        + "window.webkit={messageHandlers:{aetheric:{postMessage:function(m){try{"
        + "if(m&&m.type==='logoRect'){var s={};try{s=JSON.parse(localStorage.getItem('aetheric-menu-settings')||'{}')}catch(e){}"
        + "m.edge=(m.hidden&&!m.showLogo&&s.swipe!==false)?1:0;}"
        + "N.post(JSON.stringify(m));}catch(e){}}}}};"
        + "window.open=function(u){N.post(JSON.stringify({type:'openUrl',url:String(u)}));return null;};"
        + "window.__ahRes=function(id,st,h,b,err){var r=q[id];if(!r)return;delete q[id];"
        + "if(err){r.rej(new TypeError(err));return;}"
        + "var bin=atob(b),u=new Uint8Array(bin.length);for(var i=0;i<bin.length;i++)u[i]=bin.charCodeAt(i);"
        + "r.res(new Response((st===204||st===304)?null:u,{status:st,headers:h}));};"
        + "window.fetch=function(input,init){var url=typeof input==='string'?input:((input&&input.url)||String(input));"
        + "if(!/^https?:/i.test(url))return of.apply(this,arguments);init=init||{};"
        + "var method=String(init.method||(input&&input.method)||'GET').toUpperCase();var h={};var hh=init.headers||(input&&input.headers);"
        + "if(hh){if(Array.isArray(hh))hh.forEach(function(p){h[p[0]]=p[1]});else if(typeof hh.forEach==='function')hh.forEach(function(v,k){h[k]=v});else for(var k in hh)h[k]=hh[k];}"
        + "var body=init.body==null?'':String(init.body);"
        + "return new Promise(function(res,rej){var id=n++;q[id]={res:res,rej:rej};var sg=init.signal;"
        + "if(sg){if(sg.aborted){delete q[id];rej(new DOMException('Aborted','AbortError'));return;}"
        + "sg.addEventListener('abort',function(){if(q[id]){delete q[id];rej(new DOMException('Aborted','AbortError'));}});}"
        + "N.http(id,method,url,JSON.stringify(h),body);});};})();";

    static final String SYNC =
        "try{var s=JSON.parse(localStorage.getItem('aetheric-menu-settings')||'{}');"
        + "['antiAfk','bgKeepAlive'].forEach(function(k){if(k in s)window.AethericNative.post(JSON.stringify({type:'setting',key:k,value:!!s[k]}))});"
        + "if('fpsCap' in s)window.AethericNative.post(JSON.stringify({type:'fpsCap',value:+s.fpsCap||0}))}catch(e){}";

    public static void install(final Activity act, final byte[] icon, final byte[] star, final byte[] html) {
        sIcon = icon;
        sHtml = html;
        sInstalled = true;
        act.runOnUiThread(new Runnable() {
            public void run() {
                try {
                    if (sOverlay != null) sOverlay.detach();
                    sOverlay = new Overlay(act);
                    act.addContentView(sOverlay, new ViewGroup.LayoutParams(-1, -1));
                    sOverlay.setVisibility(sVisible ? View.VISIBLE : View.GONE);
                } catch (Throwable t) {
                    sInstalled = false;
                }
            }
        });
    }

    public static void setOverlayVisible(Activity act, final boolean v) {
        sVisible = v;
        act.runOnUiThread(new Runnable() {
            public void run() {
                if (sOverlay != null) {
                    sOverlay.setVisibility(v ? View.VISIBLE : View.GONE);
                    if (v) sOverlay.web.onResume(); else sOverlay.web.onPause();
                }
            }
        });
    }

    public static void showMenu(Activity act) {
        js(act, "window.Aetheric&&window.Aetheric.show()");
    }

    public static void hideMenu(Activity act) {
        js(act, "window.Aetheric&&window.Aetheric.hide()");
    }

    public static void toggleMenu(Activity act) {
        js(act, "window.Aetheric&&window.Aetheric.toggle()");
    }

    public static void appendLog(Activity act, String line, String detail) {
        js(act, "window.appendLog&&window.appendLog(" + JSONObject.quote(line) + ")");
    }

    public static void appendRobloxLog(Activity act, String line) {
        js(act, "window.appendRobloxLog&&window.appendRobloxLog(" + JSONObject.quote(line) + ")");
    }

    public static void showToast(final Activity act, final String msg) {
        act.runOnUiThread(new Runnable() {
            public void run() {
                if (sOverlay != null && sOverlay.ready) {
                    sOverlay.web.evaluateJavascript("window.Aetheric&&window.Aetheric.toast(" + JSONObject.quote(msg) + ")", null);
                } else {
                    Toast.makeText(act, msg, Toast.LENGTH_SHORT).show();
                }
            }
        });
    }

    public static void showCrashAlert(final Activity act, final String report) {
        act.runOnUiThread(new Runnable() {
            public void run() {
                try {
                    String p = report.length() > 1100 ? report.substring(0, 1100) + "\n..." : report;
                    new AlertDialog.Builder(act)
                        .setTitle("Aetheric Crash Detected")
                        .setMessage(p)
                        .setPositiveButton("Send Crash Report", new android.content.DialogInterface.OnClickListener() {
                            public void onClick(android.content.DialogInterface d, int w) {
                                nativeOnSendCrash(report);
                                Toast.makeText(act, "Crash report sent", Toast.LENGTH_SHORT).show();
                            }
                        })
                        .setNegativeButton("Dismiss", null)
                        .show();
                } catch (Throwable t) {
                }
            }
        });
    }

    public static void installRuntimeGuards(Context ctx) {
        if (sGuards) return;
        sGuards = true;
        final Thread.UncaughtExceptionHandler prev = Thread.getDefaultUncaughtExceptionHandler();
        Thread.setDefaultUncaughtExceptionHandler(new Thread.UncaughtExceptionHandler() {
            public void uncaughtException(Thread t, Throwable e) {
                try {
                    StringWriter sw = new StringWriter();
                    e.printStackTrace(new PrintWriter(sw));
                    String s = sw.toString();
                    if (s.length() > 3000) s = s.substring(0, 3000);
                    nativeRecordJavaCrash("Java crash on " + t.getName() + "\n" + s);
                } catch (Throwable x) {
                }
                if (prev != null) prev.uncaughtException(t, e);
            }
        });
        Context app = ctx.getApplicationContext();
        if (app instanceof Application) {
            ((Application) app).registerActivityLifecycleCallbacks(new Application.ActivityLifecycleCallbacks() {
                public void onActivityStarted(Activity a) {
                    sStarted++;
                    if (sStarted == 1) nativeOnAppForeground();
                    nativeSetForeground(true);
                }
                public void onActivityStopped(Activity a) {
                    sStarted--;
                    if (sStarted <= 0) {
                        sStarted = 0;
                        nativeSetForeground(false);
                    }
                }
                public void onActivityCreated(Activity a, Bundle b) {}
                public void onActivityResumed(Activity a) {}
                public void onActivityPaused(Activity a) {}
                public void onActivitySaveInstanceState(Activity a, Bundle b) {}
                public void onActivityDestroyed(Activity a) {}
            });
        }
        UI.post(new Runnable() {
            public void run() {
                nativeHeartbeatAck();
                UI.postDelayed(this, 1000);
            }
        });
    }

    static void js(final Activity act, final String code) {
        act.runOnUiThread(new Runnable() {
            public void run() {
                if (sOverlay != null) sOverlay.eval(code);
            }
        });
    }

    static class Overlay extends FrameLayout {
        WebView web;
        boolean ready;
        boolean hidden;
        boolean showLogo;
        boolean edge;
        float rl, rt, rr, rb;
        float dens;
        boolean open;
        ImageView bg;
        Activity act;
        List<String> pending = new ArrayList<String>();

        SurfaceView findSv(View v) {
            if (v instanceof SurfaceView && v.getWidth() > 0) return (SurfaceView) v;
            if (v instanceof ViewGroup) {
                ViewGroup g = (ViewGroup) v;
                for (int i = 0; i < g.getChildCount(); i++) {
                    SurfaceView r = findSv(g.getChildAt(i));
                    if (r != null) return r;
                }
            }
            return null;
        }

        boolean busy;
        int prevSim = -1;

        void setOpen(final boolean o) {
            act.runOnUiThread(new Runnable() {
                public void run() {
                    open = o;
                    android.view.Window w = act.getWindow();
                    if (o) {
                        if (prevSim < 0) prevSim = w.getAttributes().softInputMode;
                        w.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING);
                    } else if (prevSim >= 0) {
                        w.setSoftInputMode(prevSim);
                        prevSim = -1;
                    }
                    if (!o) {
                        final ImageView b = bg;
                        bg = null;
                        if (b != null) b.animate().alpha(0f).setDuration(200).withEndAction(new Runnable() {
                            public void run() {
                                removeView(b);
                            }
                        });
                        return;
                    }
                    if (bg != null || busy || Build.VERSION.SDK_INT < 26) return;
                    SurfaceView sv = findSv(act.getWindow().getDecorView());
                    if (sv == null) {
                        postDelayed(new Runnable() {
                            public void run() {
                                if (open && bg == null) setOpen(true);
                            }
                        }, 400);
                        return;
                    }
                    busy = true;
                    final Bitmap bm = Bitmap.createBitmap(Math.max(1, sv.getWidth() / 8), Math.max(1, sv.getHeight() / 8), Bitmap.Config.ARGB_8888);
                    try {
                        PixelCopy.request(sv, bm, new PixelCopy.OnPixelCopyFinishedListener() {
                            public void onPixelCopyFinished(int r) {
                                busy = false;
                                if (r != PixelCopy.SUCCESS) {
                                    postDelayed(new Runnable() {
                                        public void run() {
                                            if (open && bg == null) setOpen(true);
                                        }
                                    }, 400);
                                    return;
                                }
                                if (!open || bg != null) return;
                                ImageView iv = new ImageView(act);
                                iv.setScaleType(ImageView.ScaleType.FIT_XY);
                                iv.setImageBitmap(bm);
                                iv.setColorFilter(Color.argb(110, 0, 0, 0));
                                if (Build.VERSION.SDK_INT >= 31) iv.setRenderEffect(RenderEffect.createBlurEffect(14f, 14f, Shader.TileMode.CLAMP));
                                iv.setAlpha(0f);
                                addView(iv, 0, new FrameLayout.LayoutParams(-1, -1));
                                iv.animate().alpha(1f).setDuration(220);
                                bg = iv;
                            }
                        }, new Handler(Looper.getMainLooper()));
                    } catch (Throwable t) {
                        busy = false;
                    }
                }
            });
        }

        @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
        Overlay(final Activity act) {
            super(act);
            this.act = act;
            dens = act.getResources().getDisplayMetrics().density;
            setBackgroundColor(Color.TRANSPARENT);
            web = new WebView(act);
            web.setBackgroundColor(Color.TRANSPARENT);
            WebSettings s = web.getSettings();
            s.setJavaScriptEnabled(true);
            s.setDomStorageEnabled(true);
            s.setMediaPlaybackRequiresUserGesture(false);
            s.setMixedContentMode(WebSettings.MIXED_CONTENT_ALWAYS_ALLOW);
            s.setTextZoom(100);
            sUa = s.getUserAgentString();
            web.setFocusable(true);
            web.setFocusableInTouchMode(true);
            web.setVerticalScrollBarEnabled(false);
            web.setHorizontalScrollBarEnabled(false);
            web.setOverScrollMode(View.OVER_SCROLL_NEVER);
            web.addJavascriptInterface(new Host(act), "AethericNative");
            web.setWebChromeClient(new WebChromeClient() {
                public boolean onConsoleMessage(ConsoleMessage m) {
                    return true;
                }
            });
            web.setWebViewClient(new WebViewClient() {
                public WebResourceResponse shouldInterceptRequest(WebView v, android.webkit.WebResourceRequest r) {
                    String u = r.getUrl().toString();
                    if (sIcon != null && u.equals("https://cdn.troojin.com/aetheric/icon.png")) {
                        return new WebResourceResponse("image/png", null, new ByteArrayInputStream(sIcon));
                    }
                    return null;
                }
                public void onPageFinished(WebView v, String url) {
                    ready = true;
                    v.evaluateJavascript(SYNC, null);
                    for (String c : pending) v.evaluateJavascript(c, null);
                    pending.clear();
                }
                public boolean shouldOverrideUrlLoading(WebView v, android.webkit.WebResourceRequest r) {
                    return true;
                }
            });
            addView(web, new FrameLayout.LayoutParams(-1, -1));
            String h = new String(sHtml, java.nio.charset.Charset.forName("UTF-8"));
            h = h.replace("<head>", "<head><script>" + SHIM + "</script>");
            h = h.replace("window.Aetheric = { executeSource, toast, appendLog, appendRobloxLog };",
                "window.Aetheric = { executeSource, toast, appendLog, appendRobloxLog,"
                + " show(){state.exited=false;state.hidden=false;origLayout();syncVisibility();},"
                + " hide(){state.exited=true;state.hidden=true;origLayout();syncVisibility();},"
                + " toggle(){(state.hidden||state.exited)?this.show():this.hide();} };");
            web.loadDataWithBaseURL("https://aetheric.local/", h, "text/html", "UTF-8", null);
        }

        void eval(String code) {
            if (ready) web.evaluateJavascript(code, null);
            else pending.add(code);
        }

        void detach() {
            try {
                ViewGroup p = (ViewGroup) getParent();
                if (p != null) p.removeView(this);
                web.destroy();
            } catch (Throwable t) {
            }
        }

        boolean inRect(MotionEvent e) {
            return e.getX() >= rl && e.getX() <= rr && e.getY() >= rt && e.getY() <= rb;
        }

        public boolean dispatchTouchEvent(MotionEvent e) {
            if (!hidden) return super.dispatchTouchEvent(e);
            if (inRect(e) || (e.getActionMasked() != MotionEvent.ACTION_DOWN && grab)) {
                if (e.getActionMasked() == MotionEvent.ACTION_DOWN) grab = true;
                if (e.getActionMasked() == MotionEvent.ACTION_UP || e.getActionMasked() == MotionEvent.ACTION_CANCEL) grab = false;
                return super.dispatchTouchEvent(e);
            }
            if (edge) {
                web.dispatchTouchEvent(e);
            }
            return false;
        }

        boolean grab;
    }

    static class Host {
        Activity act;

        Host(Activity a) {
            act = a;
        }

        @JavascriptInterface
        public String deviceId() {
            try {
                String id = Settings.Secure.getString(act.getContentResolver(), Settings.Secure.ANDROID_ID);
                return id == null ? "unknown" : id;
            } catch (Throwable t) {
                return "unknown";
            }
        }

        @JavascriptInterface
        public void post(String json) {
            try {
                final JSONObject m = new JSONObject(json);
                String t = m.optString("type");
                if (t.equals("execute")) {
                    nativeExecute(m.optString("source"));
                } else if (t.equals("autoexec")) {
                    java.io.File f = new java.io.File(act.getFilesDir(), "Aetheric/autoexec/" + m.optString("name", "script").replaceAll("[\\\\/:*?\"<>|]", "_") + ".lua");
                    if (m.optBoolean("on")) {
                        f.getParentFile().mkdirs();
                        java.io.FileOutputStream o = new java.io.FileOutputStream(f);
                        o.write(m.optString("code").getBytes("UTF-8"));
                        o.close();
                    } else {
                        f.delete();
                    }
                } else if (t.equals("setting")) {
                    nativeOnSetting(m.optString("key"), m.optBoolean("value"));
                } else if (t.equals("fpsCap")) {
                    nativeSetFpsCap(m.optInt("value", 60));
                } else if (t.equals("logoRect")) {
                    final Overlay o = sOverlay;
                    if (o == null) return;
                    float d = o.dens;
                    float x = (float) m.optDouble("x") * d, y = (float) m.optDouble("y") * d;
                    o.rl = x - 8 * d;
                    o.rt = y - 8 * d;
                    o.rr = x + (float) m.optDouble("w") * d + 8 * d;
                    o.rb = y + (float) m.optDouble("h") * d + 8 * d;
                    o.showLogo = m.optBoolean("showLogo");
                    o.edge = m.optInt("edge") == 1;
                    o.hidden = m.optBoolean("hidden");
                    o.setOpen(!o.hidden);
                } else if (t.equals("copyText")) {
                    final String text = m.optString("text");
                    act.runOnUiThread(new Runnable() {
                        public void run() {
                            ClipboardManager cm = (ClipboardManager) act.getSystemService(Context.CLIPBOARD_SERVICE);
                            cm.setPrimaryClip(ClipData.newPlainText("Aetheric", text));
                        }
                    });
                } else if (t.equals("readClip")) {
                    final int id = m.optInt("id");
                    act.runOnUiThread(new Runnable() {
                        public void run() {
                            String text = "";
                            try {
                                ClipboardManager cm = (ClipboardManager) act.getSystemService(Context.CLIPBOARD_SERVICE);
                                ClipData cd = cm.getPrimaryClip();
                                if (cd != null && cd.getItemCount() > 0) {
                                    CharSequence c = cd.getItemAt(0).coerceToText(act);
                                    if (c != null) text = c.toString();
                                }
                            } catch (Throwable x) {
                            }
                            if (sOverlay != null) sOverlay.eval("window.__aethericResolveClip(" + id + "," + JSONObject.quote(text) + ")");
                        }
                    });
                } else if (t.equals("openUrl")) {
                    final String u = m.optString("url").trim();
                    act.runOnUiThread(new Runnable() {
                        public void run() {
                            try {
                                Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(u));
                                i.addCategory(Intent.CATEGORY_BROWSABLE);
                                try {
                                    act.startActivity(i);
                                } catch (Throwable e1) {
                                    Intent i2 = new Intent(i);
                                    i2.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                                    try {
                                        act.startActivity(i2);
                                    } catch (Throwable e2) {
                                        Intent ch = Intent.createChooser(i2, "Open link");
                                        ch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                                        act.startActivity(ch);
                                    }
                                }
                            } catch (Throwable x) {
                                if (sOverlay != null) sOverlay.eval("window.Aetheric.toast(" + JSONObject.quote("Couldn't open your browser. The link is copied, paste it in any browser.") + ")");
                            }
                        }
                    });
                }
            } catch (Throwable t) {
            }
        }

        @JavascriptInterface
        public void http(final int id, final String method, final String url, final String headers, final String body) {
            new Thread(new Runnable() {
                public void run() {
                    String out;
                    try {
                        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
                        c.setUseCaches(false);
                        c.setRequestMethod(method);
                        c.setConnectTimeout(15000);
                        c.setReadTimeout(20000);
                        c.setRequestProperty("User-Agent", sUa);
                        JSONObject h = new JSONObject(headers);
                        Iterator<String> it = h.keys();
                        while (it.hasNext()) {
                            String k = it.next();
                            c.setRequestProperty(k, h.optString(k));
                        }
                        if (body.length() > 0 && !method.equals("GET") && !method.equals("HEAD")) {
                            c.setDoOutput(true);
                            OutputStream os = c.getOutputStream();
                            os.write(body.getBytes("UTF-8"));
                            os.close();
                        }
                        int st = c.getResponseCode();
                        InputStream is = st >= 400 ? c.getErrorStream() : c.getInputStream();
                        ByteArrayOutputStream bo = new ByteArrayOutputStream();
                        if (is != null) {
                            byte[] buf = new byte[8192];
                            int n;
                            while ((n = is.read(buf)) > 0 && bo.size() < 12 * 1024 * 1024) bo.write(buf, 0, n);
                            is.close();
                        }
                        JSONObject rh = new JSONObject();
                        String ct = c.getContentType();
                        if (ct != null) rh.put("content-type", ct);
                        out = id + "," + st + "," + rh.toString() + "," + JSONObject.quote(Base64.encodeToString(bo.toByteArray(), Base64.NO_WRAP)) + ",null";
                    } catch (Throwable e) {
                        String msg = e.getMessage() == null ? "Network error" : e.getMessage();
                        out = id + ",0,{},\"\"," + JSONObject.quote(msg);
                    }
                    final String code = "window.__ahRes(" + out + ")";
                    UI.post(new Runnable() {
                        public void run() {
                            if (sOverlay != null) sOverlay.eval(code);
                        }
                    });
                }
            }).start();
        }
    }
}
