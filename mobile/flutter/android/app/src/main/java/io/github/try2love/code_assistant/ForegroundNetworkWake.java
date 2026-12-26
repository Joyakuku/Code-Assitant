package io.github.try2love.code_assistant;

import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Handler;

import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;

/**
 * A single foreground opportunity after ordinary recovery has timed out.
 * Never starts a node or transfers network details. Flutter must authenticate
 * against the original target again before granting access.
 */
final class ForegroundNetworkWake implements EventChannel.StreamHandler {
    private final ConnectivityManager manager;
    private final Handler handler;
    private final EventChannel channel;
    private EventChannel.EventSink pending;
    private Watch watch;
    private boolean foreground;

    ForegroundNetworkWake(ConnectivityManager manager, Handler handler, BinaryMessenger messenger) {
        this.manager = manager;
        this.handler = handler;
        channel = new EventChannel(messenger, "code_assistant/network_ready");
        channel.setStreamHandler(this);
    }

    void visible(boolean value) {
        foreground = value;
        if (value) start();
        else stop();
    }

    void detach() {
        visible(false);
        pending = null;
        channel.setStreamHandler(null);
    }

    @Override public void onListen(Object arguments, EventChannel.EventSink events) {
        stop();
        pending = events;
        start();
    }

    @Override public void onCancel(Object arguments) {
        pending = null;
        stop();
    }

    private void start() {
        if (!foreground || pending == null || watch != null) return;
        watch = new Watch();
        try {
            manager.registerDefaultNetworkCallback(watch, handler);
        } catch (RuntimeException unavailable) {
            watch = null;
            pending.endOfStream();
            pending = null;
        }
    }

    private void stop() {
        Watch old = watch;
        watch = null;
        if (old != null) {
            try {
                manager.unregisterNetworkCallback(old);
            } catch (RuntimeException ignored) {
                // Callbacks already queued on the main looper are inert.
            }
        }
    }

    private final class Watch extends ConnectivityManager.NetworkCallback {
        private Network active;
        private boolean validated;
        private boolean configured;

        @Override public void onAvailable(Network network) {
            active = network;
            validated = false;
            configured = false;
        }

        @Override public void onLost(Network network) {
            if (network.equals(active)) active = null;
        }

        @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities capabilities) {
            if (!network.equals(active)) return;
            validated = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
            checkReady();
        }

        @Override public void onLinkPropertiesChanged(Network network, LinkProperties properties) {
            if (!network.equals(active)) return;
            configured = properties.getInterfaceName() != null && !properties.getLinkAddresses().isEmpty();
            checkReady();
        }

        private void checkReady() {
            if (watch != this || !foreground || !validated || !configured || pending == null) return;
            EventChannel.EventSink events = pending;
            pending = null;
            stop();
            events.success(true);
        }
    }
}
