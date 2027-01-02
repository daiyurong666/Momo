package is.xyz.mpv;

import android.content.Context;
import android.graphics.Bitmap;
import android.view.Surface;
import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;

/* JADX INFO: compiled from: r8-map-id-7ee3abefafae7dbbe19d0b34fc87772d02da896fe08b9a6dae5cc7feeeeccb70 */
/* JADX INFO: loaded from: classes.dex */
@SuppressWarnings({"unchecked", "rawtypes"})
public final class MPVLib {
    public static final MPVLib INSTANCE = new MPVLib();
    private static final List<LogObserver> log_observers;
    private static final List<EventObserver> observers;

    /* JADX INFO: compiled from: r8-map-id-7ee3abefafae7dbbe19d0b34fc87772d02da896fe08b9a6dae5cc7feeeeccb70 */
    public interface EventObserver {
        void event(int i);

        void eventProperty(String str);

        void eventProperty(String str, double d);

        void eventProperty(String str, long j);

        void eventProperty(String str, String str2);

        void eventProperty(String str, boolean z);
    }

    /* JADX INFO: compiled from: r8-map-id-7ee3abefafae7dbbe19d0b34fc87772d02da896fe08b9a6dae5cc7feeeeccb70 */
    public interface LogObserver {
        void logMessage(String str, int i, String str2);
    }

    /* JADX INFO: compiled from: r8-map-id-7ee3abefafae7dbbe19d0b34fc87772d02da896fe08b9a6dae5cc7feeeeccb70 */
    public static final class MpvFormat {
        public static final MpvFormat INSTANCE = new MpvFormat();
        public static final int MPV_FORMAT_BYTE_ARRAY = 9;
        public static final int MPV_FORMAT_DOUBLE = 5;
        public static final int MPV_FORMAT_FLAG = 3;
        public static final int MPV_FORMAT_INT64 = 4;
        public static final int MPV_FORMAT_NODE = 6;
        public static final int MPV_FORMAT_NODE_ARRAY = 7;
        public static final int MPV_FORMAT_NODE_MAP = 8;
        public static final int MPV_FORMAT_NONE = 0;
        public static final int MPV_FORMAT_OSD_STRING = 2;
        public static final int MPV_FORMAT_STRING = 1;

        private MpvFormat() {
        }
    }

    /* JADX INFO: compiled from: r8-map-id-7ee3abefafae7dbbe19d0b34fc87772d02da896fe08b9a6dae5cc7feeeeccb70 */
    public static final class MpvLogLevel {
        public static final MpvLogLevel INSTANCE = new MpvLogLevel();
        public static final int MPV_LOG_LEVEL_DEBUG = 60;
        public static final int MPV_LOG_LEVEL_ERROR = 20;
        public static final int MPV_LOG_LEVEL_FATAL = 10;
        public static final int MPV_LOG_LEVEL_INFO = 40;
        public static final int MPV_LOG_LEVEL_NONE = 0;
        public static final int MPV_LOG_LEVEL_TRACE = 70;
        public static final int MPV_LOG_LEVEL_V = 50;
        public static final int MPV_LOG_LEVEL_WARN = 30;

        private MpvLogLevel() {
        }
    }

    static {
        // 与 WeBox 0.2.4(175) MPVLib 一致：先加载 libmpv 再加载 libplayer JNI 门面。
        System.loadLibrary("mpv");
        System.loadLibrary("player");
        observers = new ArrayList();
        log_observers = new ArrayList();
    }

    private MPVLib() {
    }

    public static final void addLogObserver(LogObserver logObserver) {
        logObserver.getClass();
        List<LogObserver> list = log_observers;
        synchronized (list) {
            list.add(logObserver);
        }
    }

    public static final void addObserver(EventObserver eventObserver) {
        eventObserver.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            list.add(eventObserver);
        }
    }

    public static final void event(int i) {
        List<EventObserver> list = observers;
        synchronized (list) {
            Iterator<EventObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().event(i);
            }
        }
    }

    public static final void eventProperty(String str, String str2) {
        str.getClass();
        str2.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            Iterator<EventObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().eventProperty(str, str2);
            }
        }
    }

    public static final void logMessage(String str, int i, String str2) {
        str.getClass();
        str2.getClass();
        List<LogObserver> list = log_observers;
        synchronized (list) {
            Iterator<LogObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().logMessage(str, i, str2);
            }
        }
    }

    public static final void removeLogObserver(LogObserver logObserver) {
        logObserver.getClass();
        List<LogObserver> list = log_observers;
        synchronized (list) {
            list.remove(logObserver);
        }
    }

    public static final void removeObserver(EventObserver eventObserver) {
        eventObserver.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            list.remove(eventObserver);
        }
    }

    public final native void attachSurface(Surface surface);

    public final native void command(String[] strArr);

    public final native void create(Context context);

    public final native void destroy();

    public final native void detachSurface();

    public final native Boolean getPropertyBoolean(String str);

    public final native Double getPropertyDouble(String str);

    public final native Integer getPropertyInt(String str);

    public final native String getPropertyString(String str);

    public final native Bitmap grabThumbnail(int i);

    public final native void init();

    public final native void observeProperty(String str, int i);

    public final native int setOptionString(String str, String str2);

    public final native void setPropertyBoolean(String str, boolean z);

    public final native void setPropertyDouble(String str, double d);

    public final native void setPropertyInt(String str, int i);

    public final native void setPropertyString(String str, String str2);

    public static final void eventProperty(String str, boolean z) {
        str.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            Iterator<EventObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().eventProperty(str, z);
            }
        }
    }

    public static final void eventProperty(String str, double d) {
        str.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            Iterator<EventObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().eventProperty(str, d);
            }
        }
    }

    public static final void eventProperty(String str, long j) {
        str.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            Iterator<EventObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().eventProperty(str, j);
            }
        }
    }

    /* JADX INFO: compiled from: r8-map-id-7ee3abefafae7dbbe19d0b34fc87772d02da896fe08b9a6dae5cc7feeeeccb70 */
    public static final class MpvEvent {
        public static final MpvEvent INSTANCE = new MpvEvent();
        public static final int MPV_EVENT_AUDIO_RECONFIG = 18;
        public static final int MPV_EVENT_CLIENT_MESSAGE = 16;
        public static final int MPV_EVENT_COMMAND_REPLY = 5;
        public static final int MPV_EVENT_END_FILE = 7;
        public static final int MPV_EVENT_FILE_LOADED = 8;
        public static final int MPV_EVENT_GET_PROPERTY_REPLY = 3;
        public static final int MPV_EVENT_HOOK = 25;
        public static final int MPV_EVENT_IDLE = 11;
        public static final int MPV_EVENT_LOG_MESSAGE = 2;
        public static final int MPV_EVENT_NONE = 0;
        public static final int MPV_EVENT_PLAYBACK_RESTART = 21;
        public static final int MPV_EVENT_PROPERTY_CHANGE = 22;
        public static final int MPV_EVENT_QUEUE_OVERFLOW = 24;
        public static final int MPV_EVENT_SEEK = 20;
        public static final int MPV_EVENT_SET_PROPERTY_REPLY = 4;
        public static final int MPV_EVENT_SHUTDOWN = 1;
        public static final int MPV_EVENT_START_FILE = 6;
        public static final int MPV_EVENT_TICK = 14;
        public static final int MPV_EVENT_VIDEO_RECONFIG = 17;

        private MpvEvent() {
        }

        public static /* synthetic */ void getMPV_EVENT_IDLE$annotations() {
        }

        public static /* synthetic */ void getMPV_EVENT_TICK$annotations() {
        }
    }

    public static final void eventProperty(String str) {
        str.getClass();
        List<EventObserver> list = observers;
        synchronized (list) {
            Iterator<EventObserver> it = list.iterator();
            while (it.hasNext()) {
                it.next().eventProperty(str);
            }
        }
    }
}
