package app.altriayu.jellume

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PowerManager
import android.os.Process

// Coarse resource and link conditions only. Never use appInfo here: a TV's
// display name can be a user-supplied string. No network probe or identifiers.
internal fun Context.playbackEnvironment(): Map<String, Any> = buildMap {
    put("api", Build.VERSION.SDK_INT)
    put("bits", if (Process.is64Bit()) 64 else 32)
    put("cores", Runtime.getRuntime().availableProcessors())
    // Dart computes a coarse change over a sampling interval. This process
    // lifetime value is never a report field.
    put("cpuMs", Process.getElapsedCpuTime())
    runCatching {
        val manager = getSystemService(ActivityManager::class.java) ?: return@runCatching
        val info = ActivityManager.MemoryInfo()
        manager.getMemoryInfo(info)
        put("low_ram", manager.isLowRamDevice)
        put("low_memory", info.lowMemory)
        if (info.totalMem > 0) {
            put("memory_free_pct", (info.availMem * 10 / info.totalMem).toInt() * 10)
            put("ram_gib", ((info.totalMem + (1L shl 30) - 1) shr 30).toInt())
        }
    }
    runCatching {
        val power = getSystemService(PowerManager::class.java) ?: return@runCatching
        put("power_save", power.isPowerSaveMode)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            put("thermal", power.currentThermalStatus)
        }
    }
    runCatching {
        val manager = getSystemService(ConnectivityManager::class.java) ?: return@runCatching
        val network = manager.activeNetwork
        val caps = network?.let { manager.getNetworkCapabilities(it) }
        put("link", when {
            network == null -> "offline"
            caps == null -> "unknown"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            else -> "other"
        })
        if (caps != null) {
            put("validated", caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))
        }
    }
}
