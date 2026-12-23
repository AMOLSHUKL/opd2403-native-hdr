package com.local.aosphdrbridge;

import android.os.Handler;
import android.os.HandlerThread;
import android.util.Log;
import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;
import java.lang.ref.WeakReference;
import java.lang.reflect.Method;

public final class AospHdrBridge implements IXposedHookLoadPackage {
    private static final String TAG = "AospHdrBridge";
    private static final long PRIMARY_DISPLAY_ID = 4630946941668558211L;
    private static final int DISPLAY_STATE_ON = 2;
    private static final int SF_TX_DISABLE_HWC = 1008;
    private static final String SF_INTERFACE = "android.ui.ISurfaceComposer";
    private static final float MAX_BRIGHTNESS_HARD_CAP = 2047.0f;
    private static final float MIN_RATIO_DELTA = 1.01f;
    private static final float MIN_BRIGHTNESS_DELTA = 0.5f;
    private static final long EXIT_DEBOUNCE_MS = 300L;

    // Dedicated serialized worker thread: never blocks DisplayPowerController,
    // invokes returned Runnable and SF binder tx outside DisplayManagerService.mSyncRoot.
    private static volatile Handler sDispatchHandler = null;

    // Raw state from HdrBrightnessModifier
    private static volatile boolean sRawHdrActive = false;
    private static volatile String sHdrMode = "NO_HDR";
    private static volatile float sMaxDesiredHdrRatio = 1.0f;
    private static volatile Object sHdrSpline = null;

    // Effective HDR state (kept true during EXIT_DEBOUNCE_MS to prevent rotation thrashing)
    private static volatile boolean sEffectiveHdrActive = false;

    // Cached primary display context for immediate transition dispatch
    private static volatile WeakReference<Object> sPrimaryDeviceRef = new WeakReference<>(null);
    private static volatile WeakReference<Object> sSyncRootRef = new WeakReference<>(null);
    private static volatile int sLastState = 0;
    private static volatile float sLastSdrBrightness = -1.0f;

    // SurfaceFlinger tx 1008 (disableHWC) state (mutated only on sDispatchHandler)
    private static volatile boolean sHwcDisabled = false;
    private static volatile boolean sHwcToggleFailed = false;

    // Logging / status tracking
    private static volatile boolean sAppliedHdr = false;
    private static volatile float sLastRatio = 1.0f;
    private static volatile boolean sErrorLogged = false;

    private static final Runnable sEnterRunnable = new Runnable() {
        @Override
        public void run() {
            if (!sRawHdrActive) {
                return;
            }
            sEffectiveHdrActive = true;
            dispatchCurrentState("enter");
            setDisableHwc(true, "HBM_HDR enter");
        }
    };

    private static final Runnable sExitRunnable = new Runnable() {
        @Override
        public void run() {
            if (sRawHdrActive) {
                return;
            }
            sEffectiveHdrActive = false;
            try {
                dispatchCurrentState("exit");
            } finally {
                setDisableHwc(false, "HBM_HDR exit");
            }
        }
    };

    private static final Runnable sClearHwcRunnable = new Runnable() {
        @Override
        public void run() {
            if (!sEffectiveHdrActive) {
                setDisableHwc(false, "display state off/invalid");
            }
        }
    };

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) {
        if (!"android".equals(lpparam.packageName)) {
            return;
        }
        try {
            HandlerThread thread = new HandlerThread(TAG);
            thread.start();
            sDispatchHandler = new Handler(thread.getLooper());

            Class<?> dprClass = XposedHelpers.findClass(
                    "android.hardware.display.DisplayManagerInternal$DisplayPowerRequest",
                    lpparam.classLoader);
            Class<?> builderClass = XposedHelpers.findClass(
                    "com.android.server.display.DisplayBrightnessState$Builder",
                    lpparam.classLoader);
            Class<?> offloadClass = XposedHelpers.findClass(
                    "com.android.server.display.DisplayOffloadSessionImpl",
                    lpparam.classLoader);

            XposedHelpers.findAndHookMethod(
                    "com.android.server.display.brightness.clamper.HdrBrightnessModifier",
                    lpparam.classLoader,
                    "apply",
                    dprClass,
                    builderClass,
                    new XC_MethodHook() {
                        @Override
                        protected void afterHookedMethod(MethodHookParam param) {
                            onHdrModifierApplied(param.thisObject);
                        }
                    });

            XposedHelpers.findAndHookMethod(
                    "com.android.server.display.LocalDisplayAdapter$LocalDisplayDevice",
                    lpparam.classLoader,
                    "requestDisplayStateLocked",
                    int.class,
                    float.class,
                    float.class,
                    offloadClass,
                    new XC_MethodHook() {
                        @Override
                        protected void beforeHookedMethod(MethodHookParam param) {
                            onRequestDisplayState(param);
                        }
                    });

            Log.i(TAG, "v1.2 hooks installed cleanly for OPD2403 (exitDebounce="
                    + EXIT_DEBOUNCE_MS + "ms, sfTx1008=enabled)");
            XposedBridge.log(TAG + ": v1.2 hooks installed cleanly");
        } catch (Throwable t) {
            Log.e(TAG, "Failed to install hooks", t);
            XposedBridge.log(t);
        }
    }

    private static void setDisableHwc(boolean disable, String reason) {
        if (sHwcToggleFailed || sHwcDisabled == disable) {
            return;
        }
        Object data = null;
        Method recycleMethod = null;
        try {
            Class<?> smClass = Class.forName("android.os.ServiceManager");
            Method getService = smClass.getMethod("getService", String.class);
            Object sfBinder = getService.invoke(null, "SurfaceFlinger");
            if (sfBinder == null) {
                throw new IllegalStateException("SurfaceFlinger service binder is null");
            }

            Class<?> parcelClass = Class.forName("android.os.Parcel");
            Method obtain = parcelClass.getMethod("obtain");
            Method writeToken = parcelClass.getMethod("writeInterfaceToken", String.class);
            Method writeInt = parcelClass.getMethod("writeInt", int.class);
            recycleMethod = parcelClass.getMethod("recycle");

            data = obtain.invoke(null);
            writeToken.invoke(data, SF_INTERFACE);
            writeInt.invoke(data, disable ? 1 : 0);

            Class<?> ibinderClass = Class.forName("android.os.IBinder");
            Method transact = ibinderClass.getMethod("transact", int.class, parcelClass, parcelClass, int.class);
            Boolean ok = (Boolean) transact.invoke(sfBinder, SF_TX_DISABLE_HWC, data, null, 0);
            if (ok == null || !ok) {
                throw new IllegalStateException("transact(1008) returned " + ok);
            }

            sHwcDisabled = disable;
            Log.i(TAG, "SF tx 1008 disableHWC=" + (disable ? 1 : 0) + " (" + reason + ")");
        } catch (Throwable t) {
            sHwcToggleFailed = true;
            Log.e(TAG, "SF tx 1008 disabled permanently after failure (" + reason + ")", t);
            XposedBridge.log(t);
        } finally {
            if (data != null && recycleMethod != null) {
                try {
                    recycleMethod.invoke(data);
                } catch (Throwable ignored) {
                }
            }
        }
    }

    private static void onHdrModifierApplied(Object modifier) {
        try {
            Object modeObj = XposedHelpers.getObjectField(modifier, "mMode");
            String modeName = (modeObj != null) ? modeObj.toString() : "NO_HDR";
            boolean active = "HBM_HDR".equals(modeName) || "NBM_HDR".equals(modeName);

            float maxDesired = 1.0f;
            Object spline = null;
            if (active) {
                Object data = XposedHelpers.getObjectField(modifier, "mHdrBrightnessData");
                if (data != null) {
                    spline = XposedHelpers.getObjectField(data, "sdrToHdrRatioSpline");
                    maxDesired = XposedHelpers.getFloatField(modifier, "mMaxDesiredHdrRatio");
                }
                if (spline == null || Float.isNaN(maxDesired) || Float.isInfinite(maxDesired) || maxDesired <= MIN_RATIO_DELTA) {
                    active = false;
                }
            }

            boolean prevRawActive = sRawHdrActive;
            String prevMode = sHdrMode;
            float prevMaxDesired = sMaxDesiredHdrRatio;

            sMaxDesiredHdrRatio = maxDesired;
            sHdrSpline = spline;
            sHdrMode = modeName;
            sRawHdrActive = active;

            Handler h = sDispatchHandler;
            if (active) {
                if (h != null) {
                    h.removeCallbacks(sExitRunnable);
                    h.removeCallbacks(sClearHwcRunnable);
                }
                boolean ratioChanged = prevRawActive && Math.abs(maxDesired - prevMaxDesired) > 0.25f;
                if (!prevRawActive || !modeName.equals(prevMode) || ratioChanged) {
                    Log.i(TAG, "HDR transition: " + prevMode + " -> " + modeName
                            + " active=true maxDesiredRatio=" + maxDesired);
                    sEffectiveHdrActive = true;
                    if (h != null) {
                        h.removeCallbacks(sEnterRunnable);
                        h.post(sEnterRunnable);
                    }
                }
            } else if (prevRawActive) {
                Log.i(TAG, "HDR transition: " + prevMode + " -> " + modeName
                        + " active=false (exit debounced " + EXIT_DEBOUNCE_MS + "ms)");
                if (h != null) {
                    h.removeCallbacks(sEnterRunnable);
                    h.removeCallbacks(sExitRunnable);
                    h.postDelayed(sExitRunnable, EXIT_DEBOUNCE_MS);
                } else {
                    sEffectiveHdrActive = false;
                }
            }
        } catch (Throwable t) {
            logErrorOnce("onHdrModifierApplied failed", t);
        }
    }

    private static void dispatchCurrentState(String reason) {
        try {
            Object device = sPrimaryDeviceRef.get();
            Object syncRoot = sSyncRootRef.get();
            if (device == null || syncRoot == null) {
                return;
            }
            int state = sLastState;
            float sdr = sLastSdrBrightness;
            if (state != DISPLAY_STATE_ON || Float.isNaN(sdr) || Float.isInfinite(sdr) || sdr <= 0.0f) {
                return;
            }
            Runnable r;
            synchronized (syncRoot) {
                // Re-check after acquiring lock; beforeHookedMethod applies HDR iff sEffectiveHdrActive.
                r = (Runnable) XposedHelpers.callMethod(
                        device, "requestDisplayStateLocked", state, sdr, sdr, null);
            }
            if (r != null) {
                r.run();
            }
        } catch (Throwable t) {
            logErrorOnce("dispatchCurrentState(" + reason + ") failed", t);
        }
    }

    private static void onRequestDisplayState(XC_MethodHook.MethodHookParam param) {
        try {
            Object device = param.thisObject;
            long displayId = XposedHelpers.getLongField(device, "mPhysicalDisplayId");
            if (displayId != PRIMARY_DISPLAY_ID) {
                return;
            }
            Object staticInfo = XposedHelpers.getObjectField(device, "mStaticDisplayInfo");
            if (staticInfo == null || !XposedHelpers.getBooleanField(staticInfo, "isInternal")) {
                return;
            }

            // Cache primary display + DisplayManagerService.mSyncRoot for immediate dispatch.
            if (sPrimaryDeviceRef.get() != device) {
                sPrimaryDeviceRef = new WeakReference<>(device);
            }
            if (sSyncRootRef.get() == null) {
                Object adapter = XposedHelpers.getObjectField(device, "this$0");
                if (adapter != null) {
                    Object syncRoot = XposedHelpers.callMethod(adapter, "getSyncRoot");
                    if (syncRoot != null) {
                        sSyncRootRef = new WeakReference<>(syncRoot);
                    }
                }
            }

            int state = (Integer) param.args[0];
            float origBrightness = (Float) param.args[1];
            float sdrBrightness = (Float) param.args[2];

            sLastState = state;
            if (!Float.isNaN(sdrBrightness) && !Float.isInfinite(sdrBrightness) && sdrBrightness > 0.0f) {
                sLastSdrBrightness = sdrBrightness;
            }

            if (state != DISPLAY_STATE_ON
                    || Float.isNaN(sdrBrightness)
                    || Float.isInfinite(sdrBrightness)
                    || sdrBrightness <= 0.0f) {
                Handler h = sDispatchHandler;
                if (h != null) {
                    h.removeCallbacks(sEnterRunnable);
                    h.removeCallbacks(sExitRunnable);
                    if (sHwcDisabled) {
                        h.removeCallbacks(sClearHwcRunnable);
                        h.post(sClearHwcRunnable);
                    }
                }
                sEffectiveHdrActive = false;
                if (sAppliedHdr) {
                    sAppliedHdr = false;
                    sLastRatio = 1.0f;
                    Log.i(TAG, "HDR cleared (state=" + state + " sdr=" + sdrBrightness + ")");
                }
                return;
            }

            if (!sEffectiveHdrActive) {
                if (sHwcDisabled && sDispatchHandler != null) {
                    sDispatchHandler.removeCallbacks(sClearHwcRunnable);
                    sDispatchHandler.post(sClearHwcRunnable);
                }
                if (sAppliedHdr) {
                    sAppliedHdr = false;
                    sLastRatio = 1.0f;
                    Log.i(TAG, "HDR exited -> restored sdr=" + sdrBrightness);
                }
                return;
            }

            // Preserve any Oplus ProXDR/EDR boost already applied upstream.
            if (!Float.isNaN(origBrightness) && origBrightness > sdrBrightness + MIN_BRIGHTNESS_DELTA) {
                return;
            }

            Object spline = sHdrSpline;
            float maxDesired = sMaxDesiredHdrRatio;
            if (spline == null || Float.isNaN(maxDesired) || Float.isInfinite(maxDesired) || maxDesired <= MIN_RATIO_DELTA) {
                return;
            }

            Object ddc = XposedHelpers.callMethod(device, "getDisplayDeviceConfig");
            if (ddc == null) {
                return;
            }
            Object ddcExt = XposedHelpers.callMethod(ddc, "getExtImpl");
            if (ddcExt == null) {
                return;
            }
            Object model = XposedHelpers.callMethod(ddcExt, "getBrightnessModel");
            if (model == null) {
                return;
            }

            float sdrNits = (Float) XposedHelpers.callMethod(model, "getNitFromBrightness", sdrBrightness);
            float maxPanelBrightness = (Float) XposedHelpers.callMethod(model, "getMaxPanelBrightness");
            float maxPanelNit = (Float) XposedHelpers.callMethod(model, "getMaxPanelNit");

            if (Float.isNaN(sdrNits) || Float.isInfinite(sdrNits) || sdrNits <= 0.0f
                    || Float.isNaN(maxPanelBrightness) || maxPanelBrightness <= 0.0f
                    || Float.isNaN(maxPanelNit) || maxPanelNit <= 0.0f) {
                return;
            }

            float effectiveMaxBrightness = Math.min(maxPanelBrightness, MAX_BRIGHTNESS_HARD_CAP);
            float splineRatio = (Float) XposedHelpers.callMethod(spline, "interpolate", sdrNits);
            if (Float.isNaN(splineRatio) || Float.isInfinite(splineRatio) || splineRatio <= MIN_RATIO_DELTA) {
                return;
            }

            float ratio = Math.min(maxDesired, splineRatio);
            if (ratio <= MIN_RATIO_DELTA) {
                return;
            }

            float hdrNits = Math.min(maxPanelNit, sdrNits * ratio);
            if (hdrNits <= sdrNits) {
                return;
            }

            float hdrBrightness = (Float) XposedHelpers.callMethod(model, "getBrightnessFromNit", hdrNits);
            if (Float.isNaN(hdrBrightness) || Float.isInfinite(hdrBrightness)) {
                return;
            }

            if (hdrBrightness > effectiveMaxBrightness) {
                hdrBrightness = effectiveMaxBrightness;
            }
            if (hdrBrightness <= sdrBrightness + MIN_BRIGHTNESS_DELTA) {
                return;
            }

            param.args[1] = hdrBrightness;

            if (!sAppliedHdr || Math.abs(ratio - sLastRatio) > 0.25f) {
                sAppliedHdr = true;
                sLastRatio = ratio;
                Log.i(TAG, "HDR active (" + sHdrMode + "): sdr=" + sdrBrightness
                        + " (" + sdrNits + " nits) -> hdr=" + hdrBrightness
                        + " (" + hdrNits + " nits) ratio=" + (hdrNits / sdrNits));
            }
        } catch (Throwable t) {
            logErrorOnce("onRequestDisplayState failed", t);
        }
    }

    private static void logErrorOnce(String msg, Throwable t) {
        if (!sErrorLogged) {
            sErrorLogged = true;
            Log.e(TAG, msg, t);
            XposedBridge.log(t);
        }
    }
}
