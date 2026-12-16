#include "ui/MenuView.h"
#include "fs/VirtualFS.h"
#include "network/Networking.h"
#include "ui/AethericIconData.h"
#include "ui/StarfieldData.h"

#include <android/log.h>
#include <mutex>
#include <sstream>
#include <thread>
#include <vector>

namespace {

JavaVM *gVm = nullptr;
std::mutex gUiMutex;
std::function<void(const std::string &)> gOnRunHandler;
std::vector<std::string> gLogBuffer;

bool gCompactMode = false;
bool gSidebarOnLeft = true;
bool gShowFloatingLogo = true;
bool gAntiAfk = true;
bool gBgKeepAlive = true;
int gActiveTab = 2;

jobject gActivityRef = nullptr;
jobject gDialogRef = nullptr;
jobject gConsoleTextRef = nullptr;
jobject gEditorRef = nullptr;
jobject gHomeListRef = nullptr;
jobject gHubListRef = nullptr;
jobject gPageViews[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};

static constexpr jint kColSidebarBg = static_cast<jint>(0xD6060606);
static constexpr jint kColPanelBg = static_cast<jint>(0xE008080A);
static constexpr jint kColCardBg = static_cast<jint>(0x0CFFFFFF);
static constexpr jint kColTileBg = static_cast<jint>(0x14FFFFFF);
static constexpr jint kColBorder = static_cast<jint>(0x1FFFFFFF);
static constexpr jint kColWhite = static_cast<jint>(0xFFFFFFFF);
static constexpr jint kColGray = static_cast<jint>(0x8CFFFFFF);
static constexpr jint kColDim = static_cast<jint>(0x59FFFFFF);
static constexpr jint kColCode = static_cast<jint>(0xFFD4D4D4);

JNIEnv *attachEnv(bool &didAttach) {
    didAttach = false;
    if (!gVm) return nullptr;
    JNIEnv *env = nullptr;
    if (gVm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) {
        if (gVm->AttachCurrentThread(&env, nullptr) != JNI_OK) {
            return nullptr;
        }
        didAttach = true;
    }
    return env;
}

void detachEnv(bool didAttach) {
    if (didAttach && gVm) {
        gVm->DetachCurrentThread();
    }
}

bool jniClearIfException(JNIEnv *env) {
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        return true;
    }
    return false;
}

jobject findCurrentActivity(JNIEnv *env) {
    if (gActivityRef) return gActivityRef;
    jclass atCls = env->FindClass("android/app/ActivityThread");
    if (!atCls || jniClearIfException(env)) return nullptr;
    jmethodID curAt = env->GetStaticMethodID(atCls, "currentActivityThread", "()Landroid/app/ActivityThread;");
    if (!curAt || jniClearIfException(env)) {
        env->DeleteLocalRef(atCls);
        return nullptr;
    }
    jobject at = env->CallStaticObjectMethod(atCls, curAt);
    if (!at || jniClearIfException(env)) {
        env->DeleteLocalRef(atCls);
        return nullptr;
    }
    jfieldID mActs = env->GetFieldID(atCls, "mActivities", "Landroid/util/ArrayMap;");
    if (!mActs || jniClearIfException(env)) {
        env->DeleteLocalRef(at);
        env->DeleteLocalRef(atCls);
        return nullptr;
    }
    jobject map = env->GetObjectField(at, mActs);
    env->DeleteLocalRef(at);
    env->DeleteLocalRef(atCls);
    if (!map || jniClearIfException(env)) return nullptr;

    jclass mapCls = env->FindClass("java/util/Map");
    jmethodID valuesId = (mapCls && !jniClearIfException(env)) ? env->GetMethodID(mapCls, "values", "()Ljava/util/Collection;") : nullptr;
    jobject col = (valuesId && !jniClearIfException(env)) ? env->CallObjectMethod(map, valuesId) : nullptr;
    jclass colCls = (col && !jniClearIfException(env)) ? env->FindClass("java/util/Collection") : nullptr;
    jmethodID iterId = (colCls && !jniClearIfException(env)) ? env->GetMethodID(colCls, "iterator", "()Ljava/util/Iterator;") : nullptr;
    jobject it = (iterId && !jniClearIfException(env)) ? env->CallObjectMethod(col, iterId) : nullptr;
    jclass itCls = (it && !jniClearIfException(env)) ? env->FindClass("java/util/Iterator") : nullptr;
    jmethodID hasNext = (itCls && !jniClearIfException(env)) ? env->GetMethodID(itCls, "hasNext", "()Z") : nullptr;
    jmethodID nextId = (hasNext && !jniClearIfException(env)) ? env->GetMethodID(itCls, "next", "()Ljava/lang/Object;") : nullptr;

    jobject found = nullptr;
    if (nextId && !jniClearIfException(env)) {
        while (env->CallBooleanMethod(it, hasNext)) {
            if (jniClearIfException(env)) break;
            jobject rec = env->CallObjectMethod(it, nextId);
            if (!rec || jniClearIfException(env)) break;
            jclass recCls = env->GetObjectClass(rec);
            jfieldID pausedId = (recCls && !jniClearIfException(env)) ? env->GetFieldID(recCls, "paused", "Z") : nullptr;
            jfieldID actId = (pausedId && !jniClearIfException(env)) ? env->GetFieldID(recCls, "activity", "Landroid/app/Activity;") : nullptr;
            jboolean paused = JNI_TRUE;
            jobject act = nullptr;
            if (actId && !jniClearIfException(env)) {
                paused = env->GetBooleanField(rec, pausedId);
                act = env->GetObjectField(rec, actId);
                if (jniClearIfException(env)) {
                    if (act) env->DeleteLocalRef(act);
                    act = nullptr;
                }
            }
            if (recCls) env->DeleteLocalRef(recCls);
            env->DeleteLocalRef(rec);
            if (act) {
                if (!paused) {
                    if (found) env->DeleteLocalRef(found);
                    found = act;
                    break;
                }
                if (!found) {
                    found = act;
                } else {
                    env->DeleteLocalRef(act);
                }
            }
        }
    }
    if (itCls) env->DeleteLocalRef(itCls);
    if (it) env->DeleteLocalRef(it);
    if (colCls) env->DeleteLocalRef(colCls);
    if (col) env->DeleteLocalRef(col);
    if (mapCls) env->DeleteLocalRef(mapCls);
    env->DeleteLocalRef(map);
    if (found) {
        gActivityRef = env->NewGlobalRef(found);
        env->DeleteLocalRef(found);
    }
    return gActivityRef;
}

jobject makeStyledBg(JNIEnv *env, jint fillColor, jint strokeColor, jfloat radiusDp, jfloat density) {
    jclass gdCls = env->FindClass("android/graphics/drawable/GradientDrawable");
    jmethodID ctor = env->GetMethodID(gdCls, "<init>", "()V");
    jmethodID setColor = env->GetMethodID(gdCls, "setColor", "(I)V");
    jmethodID setStroke = env->GetMethodID(gdCls, "setStroke", "(II)V");
    jmethodID setRadius = env->GetMethodID(gdCls, "setCornerRadius", "(F)V");
    jobject gd = env->NewObject(gdCls, ctor);
    env->CallVoidMethod(gd, setColor, fillColor);
    if (strokeColor != 0) {
        env->CallVoidMethod(gd, setStroke, static_cast<jint>(1 * density), strokeColor);
    }
    env->CallVoidMethod(gd, setRadius, radiusDp * density);
    env->DeleteLocalRef(gdCls);
    return gd;
}

jobject decodeBitmap(JNIEnv *env, const unsigned char *bytes, unsigned int len) {
    jclass bfCls = env->FindClass("android/graphics/BitmapFactory");
    jmethodID decId = env->GetStaticMethodID(bfCls, "decodeByteArray", "([BII)Landroid/graphics/Bitmap;");
    jbyteArray arr = env->NewByteArray(static_cast<jsize>(len));
    env->SetByteArrayRegion(arr, 0, static_cast<jsize>(len), reinterpret_cast<const jbyte *>(bytes));
    jobject bmp = env->CallStaticObjectMethod(bfCls, decId, arr, 0, static_cast<jint>(len));
    env->DeleteLocalRef(arr);
    env->DeleteLocalRef(bfCls);
    return bmp;
}

jobject makeTextLabel(JNIEnv *env, jobject ctx, const char *text, jint color, jfloat sizeSp, bool bold) {
    jclass tvCls = env->FindClass("android/widget/TextView");
    jmethodID ctor = env->GetMethodID(tvCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setText = env->GetMethodID(tvCls, "setText", "(Ljava/lang/CharSequence;)V");
    jmethodID setColor = env->GetMethodID(tvCls, "setTextColor", "(I)V");
    jmethodID setSize = env->GetMethodID(tvCls, "setTextSize", "(F)V");
    jobject tv = env->NewObject(tvCls, ctor, ctx);
    jstring js = env->NewStringUTF(text ? text : "");
    env->CallVoidMethod(tv, setText, js);
    env->CallVoidMethod(tv, setColor, color);
    env->CallVoidMethod(tv, setSize, sizeSp);
    if (bold) {
        jclass tfCls = env->FindClass("android/graphics/Typeface");
        jfieldID defBold = env->GetStaticFieldID(tfCls, "DEFAULT_BOLD", "Landroid/graphics/Typeface;");
        jobject tf = env->GetStaticObjectField(tfCls, defBold);
        jmethodID setTf = env->GetMethodID(tvCls, "setTypeface", "(Landroid/graphics/Typeface;)V");
        env->CallVoidMethod(tv, setTf, tf);
        env->DeleteLocalRef(tf);
        env->DeleteLocalRef(tfCls);
    }
    env->DeleteLocalRef(js);
    env->DeleteLocalRef(tvCls);
    return tv;
}

jobject makeButtonView(JNIEnv *env, jobject ctx, const char *label, jint fillColor, jint textColor, jfloat radiusDp, jfloat density) {
    jclass btnCls = env->FindClass("android/widget/Button");
    jmethodID ctor = env->GetMethodID(btnCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setText = env->GetMethodID(btnCls, "setText", "(Ljava/lang/CharSequence;)V");
    jmethodID setColor = env->GetMethodID(btnCls, "setTextColor", "(I)V");
    jmethodID setSize = env->GetMethodID(btnCls, "setTextSize", "(F)V");
    jmethodID setAllCaps = env->GetMethodID(btnCls, "setAllCaps", "(Z)V");
    jmethodID setBg = env->GetMethodID(btnCls, "setBackground", "(Landroid/graphics/drawable/Drawable;)V");
    jmethodID setPad = env->GetMethodID(btnCls, "setPadding", "(IIII)V");
    jobject btn = env->NewObject(btnCls, ctor, ctx);
    jstring js = env->NewStringUTF(label ? label : "");
    env->CallVoidMethod(btn, setText, js);
    env->CallVoidMethod(btn, setColor, textColor);
    env->CallVoidMethod(btn, setSize, 13.0f);
    env->CallVoidMethod(btn, setAllCaps, JNI_FALSE);
    jobject bg = makeStyledBg(env, fillColor, kColBorder, radiusDp, density);
    env->CallVoidMethod(btn, setBg, bg);
    jint px = static_cast<jint>(12 * density);
    jint py = static_cast<jint>(8 * density);
    env->CallVoidMethod(btn, setPad, px, py, px, py);
    env->DeleteLocalRef(bg);
    env->DeleteLocalRef(js);
    env->DeleteLocalRef(btnCls);
    return btn;
}

void addWithParams(JNIEnv *env, jobject parent, jobject child, jint w, jint h, jfloat weight, jint marginBottom) {
    jclass llCls = env->FindClass("android/widget/LinearLayout");
    jclass lpCls = env->FindClass("android/widget/LinearLayout$LayoutParams");
    jmethodID lpCtor = env->GetMethodID(lpCls, "<init>", "(IIF)V");
    jmethodID setMargins = env->GetMethodID(lpCls, "setMargins", "(IIII)V");
    jmethodID addView = env->GetMethodID(llCls, "addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V");
    jobject lp = env->NewObject(lpCls, lpCtor, w, h, weight);
    if (marginBottom > 0) {
        env->CallVoidMethod(lp, setMargins, 0, 0, 0, marginBottom);
    }
    env->CallVoidMethod(parent, addView, child, lp);
    env->DeleteLocalRef(lp);
    env->DeleteLocalRef(lpCls);
    env->DeleteLocalRef(llCls);
}

jobject buildHomePage(JNIEnv *env, jobject ctx, jfloat density) {
    jclass llCls = env->FindClass("android/widget/LinearLayout");
    jmethodID ctor = env->GetMethodID(llCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setOrient = env->GetMethodID(llCls, "setOrientation", "(I)V");
    jobject page = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(page, setOrient, 1);

    jobject header = makeTextLabel(env, ctx, "Home", kColWhite, 16.0f, true);
    addWithParams(env, page, header, -1, -2, 0.0f, static_cast<jint>(8 * density));
    env->DeleteLocalRef(header);

    jobject listCol = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(listCol, setOrient, 1);
    auto scripts = AethericVirtualFS::shared().listFiles("scripts");
    if (scripts.empty()) {
        jobject emptyLbl = makeTextLabel(env, ctx, "No saved scripts yet", kColGray, 13.0f, false);
        addWithParams(env, listCol, emptyLbl, -1, -2, 0.0f, 0);
        env->DeleteLocalRef(emptyLbl);
    } else {
        for (const auto &s : scripts) {
            jobject row = makeButtonView(env, ctx, s.c_str(), kColCardBg, kColWhite, 10.0f, density);
            addWithParams(env, listCol, row, -1, -2, 0.0f, static_cast<jint>(6 * density));
            env->DeleteLocalRef(row);
        }
    }
    gHomeListRef = env->NewGlobalRef(listCol);
    addWithParams(env, page, listCol, -1, 0, 1.0f, 0);
    env->DeleteLocalRef(listCol);
    env->DeleteLocalRef(llCls);
    return page;
}

jobject buildHubPage(JNIEnv *env, jobject ctx, jfloat density) {
    jclass llCls = env->FindClass("android/widget/LinearLayout");
    jmethodID ctor = env->GetMethodID(llCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setOrient = env->GetMethodID(llCls, "setOrientation", "(I)V");
    jobject page = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(page, setOrient, 1);

    jobject header = makeTextLabel(env, ctx, "Script Hub", kColWhite, 16.0f, true);
    addWithParams(env, page, header, -1, -2, 0.0f, static_cast<jint>(8 * density));
    env->DeleteLocalRef(header);

    jobject listCol = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(listCol, setOrient, 1);
    jobject hintLbl = makeTextLabel(env, ctx, "Search ScriptBlox scripts", kColGray, 13.0f, false);
    addWithParams(env, listCol, hintLbl, -1, -2, 0.0f, 0);
    env->DeleteLocalRef(hintLbl);

    gHubListRef = env->NewGlobalRef(listCol);
    addWithParams(env, page, listCol, -1, 0, 1.0f, 0);
    env->DeleteLocalRef(listCol);
    env->DeleteLocalRef(llCls);
    return page;
}

jobject buildExecutorPage(JNIEnv *env, jobject ctx, jfloat density) {
    jclass llCls = env->FindClass("android/widget/LinearLayout");
    jmethodID ctor = env->GetMethodID(llCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setOrient = env->GetMethodID(llCls, "setOrientation", "(I)V");
    jobject page = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(page, setOrient, 1);

    jobject header = makeTextLabel(env, ctx, "Executor", kColWhite, 16.0f, true);
    addWithParams(env, page, header, -1, -2, 0.0f, static_cast<jint>(8 * density));
    env->DeleteLocalRef(header);

    jclass etCls = env->FindClass("android/widget/EditText");
    jmethodID etCtor = env->GetMethodID(etCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setHint = env->GetMethodID(etCls, "setHint", "(Ljava/lang/CharSequence;)V");
    jmethodID setHintCol = env->GetMethodID(etCls, "setHintTextColor", "(I)V");
    jmethodID setColor = env->GetMethodID(etCls, "setTextColor", "(I)V");
    jmethodID setSize = env->GetMethodID(etCls, "setTextSize", "(F)V");
    jmethodID setGrav = env->GetMethodID(etCls, "setGravity", "(I)V");
    jmethodID setBg = env->GetMethodID(etCls, "setBackground", "(Landroid/graphics/drawable/Drawable;)V");
    jmethodID setPad = env->GetMethodID(etCls, "setPadding", "(IIII)V");

    jobject editor = env->NewObject(etCls, etCtor, ctx);
    jstring jHint = env->NewStringUTF("-- Paste or write Luau script");
    env->CallVoidMethod(editor, setHint, jHint);
    env->CallVoidMethod(editor, setHintCol, kColDim);
    env->CallVoidMethod(editor, setColor, kColCode);
    env->CallVoidMethod(editor, setSize, 13.0f);
    env->CallVoidMethod(editor, setGrav, 0x30 | 0x03);
    jobject edBg = makeStyledBg(env, kColCardBg, kColBorder, 12.0f, density);
    env->CallVoidMethod(editor, setBg, edBg);
    jint p10 = static_cast<jint>(10 * density);
    env->CallVoidMethod(editor, setPad, p10, p10, p10, p10);
    gEditorRef = env->NewGlobalRef(editor);
    addWithParams(env, page, editor, -1, 0, 1.0f, static_cast<jint>(8 * density));
    env->DeleteLocalRef(edBg);
    env->DeleteLocalRef(jHint);
    env->DeleteLocalRef(editor);
    env->DeleteLocalRef(etCls);

    jobject btnRow = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(btnRow, setOrient, 0);
    jobject runBtn = makeButtonView(env, ctx, "Execute", kColTileBg, kColWhite, 10.0f, density);
    jobject clrBtn = makeButtonView(env, ctx, "Clear", kColCardBg, kColGray, 10.0f, density);
    jobject pasteBtn = makeButtonView(env, ctx, "Paste", kColCardBg, kColGray, 10.0f, density);
    addWithParams(env, btnRow, runBtn, 0, -2, 1.0f, 0);
    addWithParams(env, btnRow, clrBtn, 0, -2, 1.0f, 0);
    addWithParams(env, btnRow, pasteBtn, 0, -2, 1.0f, 0);
    addWithParams(env, page, btnRow, -1, -2, 0.0f, 0);
    env->DeleteLocalRef(runBtn);
    env->DeleteLocalRef(clrBtn);
    env->DeleteLocalRef(pasteBtn);
    env->DeleteLocalRef(btnRow);
    env->DeleteLocalRef(llCls);
    return page;
}

jobject buildLogsPage(JNIEnv *env, jobject ctx, jfloat density) {
    jclass llCls = env->FindClass("android/widget/LinearLayout");
    jmethodID ctor = env->GetMethodID(llCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setOrient = env->GetMethodID(llCls, "setOrientation", "(I)V");
    jobject page = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(page, setOrient, 1);

    jobject header = makeTextLabel(env, ctx, "Console", kColWhite, 16.0f, true);
    addWithParams(env, page, header, -1, -2, 0.0f, static_cast<jint>(8 * density));
    env->DeleteLocalRef(header);

    jclass svCls = env->FindClass("android/widget/ScrollView");
    jmethodID svCtor = env->GetMethodID(svCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID svAdd = env->GetMethodID(svCls, "addView", "(Landroid/view/View;)V");
    jmethodID svSetBg = env->GetMethodID(svCls, "setBackground", "(Landroid/graphics/drawable/Drawable;)V");
    jobject sv = env->NewObject(svCls, svCtor, ctx);
    jobject svBg = makeStyledBg(env, kColCardBg, kColBorder, 12.0f, density);
    env->CallVoidMethod(sv, svSetBg, svBg);

    jobject consoleTv = makeTextLabel(env, ctx, "", kColGray, 12.0f, false);
    gConsoleTextRef = env->NewGlobalRef(consoleTv);
    env->CallVoidMethod(sv, svAdd, consoleTv);
    addWithParams(env, page, sv, -1, 0, 1.0f, 0);
    env->DeleteLocalRef(consoleTv);
    env->DeleteLocalRef(svBg);
    env->DeleteLocalRef(sv);
    env->DeleteLocalRef(svCls);
    env->DeleteLocalRef(llCls);
    return page;
}

jobject buildSettingsPage(JNIEnv *env, jobject ctx, jfloat density) {
    jclass llCls = env->FindClass("android/widget/LinearLayout");
    jmethodID ctor = env->GetMethodID(llCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID setOrient = env->GetMethodID(llCls, "setOrientation", "(I)V");
    jobject page = env->NewObject(llCls, ctor, ctx);
    env->CallVoidMethod(page, setOrient, 1);

    jobject header = makeTextLabel(env, ctx, "Settings", kColWhite, 16.0f, true);
    addWithParams(env, page, header, -1, -2, 0.0f, static_cast<jint>(8 * density));
    env->DeleteLocalRef(header);

    jclass swCls = env->FindClass("android/widget/Switch");
    jmethodID swCtor = env->GetMethodID(swCls, "<init>", "(Landroid/content/Context;)V");
    jmethodID swSetText = env->GetMethodID(swCls, "setText", "(Ljava/lang/CharSequence;)V");
    jmethodID swSetColor = env->GetMethodID(swCls, "setTextColor", "(I)V");
    jmethodID swSetChecked = env->GetMethodID(swCls, "setChecked", "(Z)V");

    struct SettingItem {
        const char *title;
        bool val;
    };
    SettingItem items[] = {
        {"Compact menu", gCompactMode},
        {"Sidebar on left", gSidebarOnLeft},
        {"Floating button", gShowFloatingLogo},
        {"Anti-AFK (20-min idle kick)", gAntiAfk},
        {"Background keepalive", gBgKeepAlive}
    };
    for (const auto &it : items) {
        jobject sw = env->NewObject(swCls, swCtor, ctx);
        jstring js = env->NewStringUTF(it.title);
        env->CallVoidMethod(sw, swSetText, js);
        env->CallVoidMethod(sw, swSetColor, kColWhite);
        env->CallVoidMethod(sw, swSetChecked, it.val ? JNI_TRUE : JNI_FALSE);
        addWithParams(env, page, sw, -1, -2, 0.0f, static_cast<jint>(8 * density));
        env->DeleteLocalRef(js);
        env->DeleteLocalRef(sw);
    }
    env->DeleteLocalRef(swCls);
    env->DeleteLocalRef(llCls);
    return page;
}

void syncConsoleText(JNIEnv *env) {
    if (!env || !gConsoleTextRef) return;
    std::string combined;
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        for (size_t i = 0; i < gLogBuffer.size(); i++) {
            if (i > 0) combined.push_back('\n');
            combined += gLogBuffer[i];
        }
    }
    jclass tvCls = env->GetObjectClass(gConsoleTextRef);
    jmethodID setText = env->GetMethodID(tvCls, "setText", "(Ljava/lang/CharSequence;)V");
    jstring js = env->NewStringUTF(combined.c_str());
    env->CallVoidMethod(gConsoleTextRef, setText, js);
    if (env->ExceptionCheck()) env->ExceptionClear();
    env->DeleteLocalRef(js);
    env->DeleteLocalRef(tvCls);
}

}

void ModMenuManager::setJavaVM(JavaVM *vm) {
    gVm = vm;
}

void ModMenuManager::setup() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jobject act = findCurrentActivity(env);
    if (act) {
        jclass ctxCls = env->FindClass("android/content/Context");
        jmethodID getFilesDir = env->GetMethodID(ctxCls, "getFilesDir", "()Ljava/io/File;");
        jobject filesDir = env->CallObjectMethod(act, getFilesDir);
        if (filesDir && !env->ExceptionCheck()) {
            jclass fCls = env->GetObjectClass(filesDir);
            jmethodID getAbs = env->GetMethodID(fCls, "getAbsolutePath", "()Ljava/lang/String;");
            jstring jPath = static_cast<jstring>(env->CallObjectMethod(filesDir, getAbs));
            if (jPath && !env->ExceptionCheck()) {
                const char *p = env->GetStringUTFChars(jPath, nullptr);
                if (p) {
                    AethericVirtualFS::shared().setRootPath(std::string(p) + "/Aetheric");
                    env->ReleaseStringUTFChars(jPath, p);
                }
                env->DeleteLocalRef(jPath);
            }
            env->DeleteLocalRef(fCls);
            env->DeleteLocalRef(filesDir);
        }
        if (env->ExceptionCheck()) env->ExceptionClear();
        env->DeleteLocalRef(ctxCls);
    }
    detachEnv(didAttach);
}

void ModMenuManager::showMenu() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jobject act = findCurrentActivity(env);
    if (!act) {
        detachEnv(didAttach);
        return;
    }

    jclass actCls = env->GetObjectClass(act);
    jmethodID getRes = env->GetMethodID(actCls, "getResources", "()Landroid/content/res/Resources;");
    jobject res = env->CallObjectMethod(act, getRes);
    jclass resCls = env->GetObjectClass(res);
    jmethodID getDm = env->GetMethodID(resCls, "getDisplayMetrics", "()Landroid/util/DisplayMetrics;");
    jobject dm = env->CallObjectMethod(res, getDm);
    jclass dmCls = env->GetObjectClass(dm);
    jfieldID densId = env->GetFieldID(dmCls, "density", "F");
    jfloat density = env->GetFloatField(dm, densId);
    env->DeleteLocalRef(dmCls);
    env->DeleteLocalRef(dm);
    env->DeleteLocalRef(resCls);
    env->DeleteLocalRef(res);
    env->DeleteLocalRef(actCls);

    if (!gDialogRef) {
        jclass dlgCls = env->FindClass("android/app/Dialog");
        jmethodID dlgCtor = env->GetMethodID(dlgCls, "<init>", "(Landroid/content/Context;)V");
        jobject dlg = env->NewObject(dlgCls, dlgCtor, act);
        jmethodID reqFeat = env->GetMethodID(dlgCls, "requestWindowFeature", "(I)Z");
        env->CallBooleanMethod(dlg, reqFeat, 1);

        jclass flCls = env->FindClass("android/widget/FrameLayout");
        jmethodID flCtor = env->GetMethodID(flCls, "<init>", "(Landroid/content/Context;)V");
        jmethodID flAdd = env->GetMethodID(flCls, "addView", "(Landroid/view/View;)V");
        jmethodID flSetBg = env->GetMethodID(flCls, "setBackground", "(Landroid/graphics/drawable/Drawable;)V");
        jobject container = env->NewObject(flCls, flCtor, act);
        jobject shellBg = makeStyledBg(env, kColPanelBg, kColBorder, 16.0f, density);
        env->CallVoidMethod(container, flSetBg, shellBg);
        env->DeleteLocalRef(shellBg);

        jobject starBmp = decodeBitmap(env, kStarfieldJpg, kStarfieldJpgLen);
        if (starBmp) {
            jclass ivCls = env->FindClass("android/widget/ImageView");
            jmethodID ivCtor = env->GetMethodID(ivCls, "<init>", "(Landroid/content/Context;)V");
            jmethodID setBmp = env->GetMethodID(ivCls, "setImageBitmap", "(Landroid/graphics/Bitmap;)V");
            jmethodID setAlpha = env->GetMethodID(ivCls, "setImageAlpha", "(I)V");
            jclass stCls = env->FindClass("android/widget/ImageView$ScaleType");
            jfieldID ccId = env->GetStaticFieldID(stCls, "CENTER_CROP", "Landroid/widget/ImageView$ScaleType;");
            jobject cc = env->GetStaticObjectField(stCls, ccId);
            jmethodID setScale = env->GetMethodID(ivCls, "setScaleType", "(Landroid/widget/ImageView$ScaleType;)V");
            jobject bgIv = env->NewObject(ivCls, ivCtor, act);
            env->CallVoidMethod(bgIv, setBmp, starBmp);
            env->CallVoidMethod(bgIv, setAlpha, 90);
            env->CallVoidMethod(bgIv, setScale, cc);
            env->CallVoidMethod(container, flAdd, bgIv);
            env->DeleteLocalRef(cc);
            env->DeleteLocalRef(stCls);
            env->DeleteLocalRef(bgIv);
            env->DeleteLocalRef(ivCls);
            env->DeleteLocalRef(starBmp);
        }

        jclass llCls = env->FindClass("android/widget/LinearLayout");
        jmethodID llCtor = env->GetMethodID(llCls, "<init>", "(Landroid/content/Context;)V");
        jmethodID setOrient = env->GetMethodID(llCls, "setOrientation", "(I)V");
        jmethodID setPad = env->GetMethodID(llCls, "setPadding", "(IIII)V");
        jmethodID setBg = env->GetMethodID(llCls, "setBackground", "(Landroid/graphics/drawable/Drawable;)V");

        jobject rootRow = env->NewObject(llCls, llCtor, act);
        env->CallVoidMethod(rootRow, setOrient, 0);

        jobject sidebar = env->NewObject(llCls, llCtor, act);
        env->CallVoidMethod(sidebar, setOrient, 1);
        jint p10 = static_cast<jint>(10 * density);
        env->CallVoidMethod(sidebar, setPad, p10, p10, p10, p10);
        jobject sideBg = makeStyledBg(env, kColSidebarBg, kColBorder, 14.0f, density);
        env->CallVoidMethod(sidebar, setBg, sideBg);
        env->DeleteLocalRef(sideBg);

        jobject iconBmp = decodeBitmap(env, kAethericIconPng, kAethericIconPngLen);
        if (iconBmp) {
            jclass ivCls = env->FindClass("android/widget/ImageView");
            jmethodID ivCtor = env->GetMethodID(ivCls, "<init>", "(Landroid/content/Context;)V");
            jmethodID setBmp = env->GetMethodID(ivCls, "setImageBitmap", "(Landroid/graphics/Bitmap;)V");
            jobject iconIv = env->NewObject(ivCls, ivCtor, act);
            env->CallVoidMethod(iconIv, setBmp, iconBmp);
            jint sz28 = static_cast<jint>(28 * density);
            addWithParams(env, sidebar, iconIv, sz28, sz28, 0.0f, static_cast<jint>(8 * density));
            env->DeleteLocalRef(iconIv);
            env->DeleteLocalRef(ivCls);
            env->DeleteLocalRef(iconBmp);
        }

        jobject brand = makeTextLabel(env, act, "Aetheric", kColWhite, 15.0f, true);
        addWithParams(env, sidebar, brand, -1, -2, 0.0f, static_cast<jint>(10 * density));
        env->DeleteLocalRef(brand);

        const char *navNames[5] = {"Home", "Hub", "Executor", "Logs", "Settings"};
        for (int i = 0; i < 5; i++) {
            jint bgCol = (i == gActiveTab) ? kColTileBg : kColCardBg;
            jint txtCol = (i == gActiveTab) ? kColWhite : kColGray;
            jobject navBtn = makeButtonView(env, act, navNames[i], bgCol, txtCol, 10.0f, density);
            addWithParams(env, sidebar, navBtn, -1, -2, 0.0f, static_cast<jint>(6 * density));
            env->DeleteLocalRef(navBtn);
        }

        jobject contentStack = env->NewObject(flCls, flCtor, act);
        env->CallVoidMethod(contentStack, setPad, p10, p10, p10, p10);
        jobject pages[5] = {
            buildHomePage(env, act, density),
            buildHubPage(env, act, density),
            buildExecutorPage(env, act, density),
            buildLogsPage(env, act, density),
            buildSettingsPage(env, act, density)
        };
        jclass vCls = env->FindClass("android/view/View");
        jmethodID setVis = env->GetMethodID(vCls, "setVisibility", "(I)V");
        for (int i = 0; i < 5; i++) {
            env->CallVoidMethod(pages[i], setVis, (i == gActiveTab) ? 0 : 8);
            env->CallVoidMethod(contentStack, flAdd, pages[i]);
            gPageViews[i] = env->NewGlobalRef(pages[i]);
            env->DeleteLocalRef(pages[i]);
        }
        env->DeleteLocalRef(vCls);

        jint sideW = static_cast<jint>(150 * density);
        if (gSidebarOnLeft) {
            addWithParams(env, rootRow, sidebar, sideW, -1, 0.0f, 0);
            addWithParams(env, rootRow, contentStack, 0, -1, 1.0f, 0);
        } else {
            addWithParams(env, rootRow, contentStack, 0, -1, 1.0f, 0);
            addWithParams(env, rootRow, sidebar, sideW, -1, 0.0f, 0);
        }
        env->CallVoidMethod(container, flAdd, rootRow);

        jmethodID setContent = env->GetMethodID(dlgCls, "setContentView", "(Landroid/view/View;)V");
        env->CallVoidMethod(dlg, setContent, container);
        gDialogRef = env->NewGlobalRef(dlg);

        env->DeleteLocalRef(contentStack);
        env->DeleteLocalRef(sidebar);
        env->DeleteLocalRef(rootRow);
        env->DeleteLocalRef(llCls);
        env->DeleteLocalRef(container);
        env->DeleteLocalRef(flCls);
        env->DeleteLocalRef(dlg);
        env->DeleteLocalRef(dlgCls);
    }

    syncConsoleText(env);
    if (gDialogRef) {
        jclass dlgCls = env->GetObjectClass(gDialogRef);
        jmethodID showId = env->GetMethodID(dlgCls, "show", "()V");
        env->CallVoidMethod(gDialogRef, showId);
        if (env->ExceptionCheck()) env->ExceptionClear();
        env->DeleteLocalRef(dlgCls);
    }
    detachEnv(didAttach);
}

void ModMenuManager::hideMenu() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env || !gDialogRef) {
        detachEnv(didAttach);
        return;
    }
    jclass dlgCls = env->GetObjectClass(gDialogRef);
    jmethodID hideId = env->GetMethodID(dlgCls, "hide", "()V");
    env->CallVoidMethod(gDialogRef, hideId);
    if (env->ExceptionCheck()) env->ExceptionClear();
    env->DeleteLocalRef(dlgCls);
    detachEnv(didAttach);
}

void ModMenuManager::toggleMenu() {
    showMenu();
}

void ModMenuManager::unloadMenu() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (env) {
        if (gDialogRef) {
            jclass dlgCls = env->GetObjectClass(gDialogRef);
            jmethodID dismissId = env->GetMethodID(dlgCls, "dismiss", "()V");
            env->CallVoidMethod(gDialogRef, dismissId);
            if (env->ExceptionCheck()) env->ExceptionClear();
            env->DeleteLocalRef(dlgCls);
            env->DeleteGlobalRef(gDialogRef);
            gDialogRef = nullptr;
        }
        for (int i = 0; i < 5; i++) {
            if (gPageViews[i]) {
                env->DeleteGlobalRef(gPageViews[i]);
                gPageViews[i] = nullptr;
            }
        }
        if (gConsoleTextRef) { env->DeleteGlobalRef(gConsoleTextRef); gConsoleTextRef = nullptr; }
        if (gEditorRef) { env->DeleteGlobalRef(gEditorRef); gEditorRef = nullptr; }
        if (gHomeListRef) { env->DeleteGlobalRef(gHomeListRef); gHomeListRef = nullptr; }
        if (gHubListRef) { env->DeleteGlobalRef(gHubListRef); gHubListRef = nullptr; }
    }
    detachEnv(didAttach);
}

void ModMenuManager::appendLog(const std::string &line) {
    __android_log_print(ANDROID_LOG_INFO, "Aetheric", "%s", line.c_str());
    {
        std::lock_guard<std::mutex> lock(gUiMutex);
        gLogBuffer.push_back(line);
        if (gLogBuffer.size() > 300) {
            gLogBuffer.erase(gLogBuffer.begin());
        }
    }
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (env && gConsoleTextRef) {
        syncConsoleText(env);
    }
    detachEnv(didAttach);
}

void ModMenuManager::showToast(const std::string &message) {
    appendLog("[Toast] " + message);
}

void ModMenuManager::setOnRunScript(std::function<void(const std::string &)> handler) {
    std::lock_guard<std::mutex> lock(gUiMutex);
    gOnRunHandler = std::move(handler);
}

std::string ModMenuManager::getClipboardText() {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return "";
    jobject act = findCurrentActivity(env);
    if (!act) {
        detachEnv(didAttach);
        return "";
    }
    jclass ctxCls = env->FindClass("android/content/Context");
    jmethodID getSvc = env->GetMethodID(ctxCls, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;");
    jstring jClip = env->NewStringUTF("clipboard");
    jobject cm = env->CallObjectMethod(act, getSvc, jClip);
    std::string out;
    if (cm && !env->ExceptionCheck()) {
        jclass cmCls = env->GetObjectClass(cm);
        jmethodID getPrimary = env->GetMethodID(cmCls, "getPrimaryClip", "()Landroid/content/ClipData;");
        jobject cd = env->CallObjectMethod(cm, getPrimary);
        if (cd && !env->ExceptionCheck()) {
            jclass cdCls = env->GetObjectClass(cd);
            jmethodID getCount = env->GetMethodID(cdCls, "getItemCount", "()I");
            if (env->CallIntMethod(cd, getCount) > 0) {
                jmethodID getItem = env->GetMethodID(cdCls, "getItemAt", "(I)Landroid/content/ClipData$Item;");
                jobject item = env->CallObjectMethod(cd, getItem, 0);
                jclass itemCls = env->GetObjectClass(item);
                jmethodID getText = env->GetMethodID(itemCls, "getText", "()Ljava/lang/CharSequence;");
                jobject cs = env->CallObjectMethod(item, getText);
                if (cs) {
                    jclass csCls = env->GetObjectClass(cs);
                    jmethodID toStr = env->GetMethodID(csCls, "toString", "()Ljava/lang/String;");
                    jstring js = static_cast<jstring>(env->CallObjectMethod(cs, toStr));
                    if (js) {
                        const char *p = env->GetStringUTFChars(js, nullptr);
                        if (p) {
                            out = p;
                            env->ReleaseStringUTFChars(js, p);
                        }
                        env->DeleteLocalRef(js);
                    }
                    env->DeleteLocalRef(csCls);
                    env->DeleteLocalRef(cs);
                }
                env->DeleteLocalRef(itemCls);
                env->DeleteLocalRef(item);
            }
            env->DeleteLocalRef(cdCls);
            env->DeleteLocalRef(cd);
        }
        env->DeleteLocalRef(cmCls);
        env->DeleteLocalRef(cm);
    }
    if (env->ExceptionCheck()) env->ExceptionClear();
    env->DeleteLocalRef(jClip);
    env->DeleteLocalRef(ctxCls);
    detachEnv(didAttach);
    return out;
}

void ModMenuManager::setClipboardText(const std::string &text) {
    bool didAttach = false;
    JNIEnv *env = attachEnv(didAttach);
    if (!env) return;
    jobject act = findCurrentActivity(env);
    if (!act) {
        detachEnv(didAttach);
        return;
    }
    jclass ctxCls = env->FindClass("android/content/Context");
    jmethodID getSvc = env->GetMethodID(ctxCls, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;");
    jstring jClip = env->NewStringUTF("clipboard");
    jobject cm = env->CallObjectMethod(act, getSvc, jClip);
    if (cm && !env->ExceptionCheck()) {
        jclass cdCls = env->FindClass("android/content/ClipData");
        jmethodID newPlain = env->GetStaticMethodID(cdCls, "newPlainText", "(Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Landroid/content/ClipData;");
        jstring jLbl = env->NewStringUTF("Aetheric");
        jstring jTxt = env->NewStringUTF(text.c_str());
        jobject cd = env->CallStaticObjectMethod(cdCls, newPlain, jLbl, jTxt);
        jclass cmCls = env->GetObjectClass(cm);
        jmethodID setPrim = env->GetMethodID(cmCls, "setPrimaryClip", "(Landroid/content/ClipData;)V");
        env->CallVoidMethod(cm, setPrim, cd);
        env->DeleteLocalRef(cmCls);
        env->DeleteLocalRef(cd);
        env->DeleteLocalRef(jTxt);
        env->DeleteLocalRef(jLbl);
        env->DeleteLocalRef(cdCls);
        env->DeleteLocalRef(cm);
    }
    if (env->ExceptionCheck()) env->ExceptionClear();
    env->DeleteLocalRef(jClip);
    env->DeleteLocalRef(ctxCls);
    detachEnv(didAttach);
}

bool ModMenuManager::isAntiAfkEnabled() {
    std::lock_guard<std::mutex> lock(gUiMutex);
    return gAntiAfk;
}

bool ModMenuManager::isBgKeepAliveEnabled() {
    std::lock_guard<std::mutex> lock(gUiMutex);
    return gBgKeepAlive;
}
