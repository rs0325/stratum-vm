/*
 * Copyright (c) 2026, Stratum VM Contributors. All rights reserved.
 * DO NOT ALTER OR REMOVE COPYRIGHT NOTICES OR THIS FILE HEADER.
 *
 * This code is free software; you can redistribute it and/or modify it
 * under the terms of the GNU General Public License version 2 only, as
 * published by the Free Software Foundation.
 *
 * This code is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
 * FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License
 * version 2 for more details (a copy is included in the LICENSE file that
 * accompanied this code).
 */

#include "precompiled.hpp"
#include "compiler/compiler_globals.hpp"
#include "gc/shared/gc_globals.hpp"
#include "gc/shared/tlab_globals.hpp"
#include "jvm_io.h"
#include "logging/log.hpp"
#include "runtime/arguments.hpp"
#include "runtime/globals.hpp"
#include "runtime/globals_extension.hpp"
#include "runtime/java.hpp"
#include "runtime/os.hpp"
#include "runtime/stratumProfile.hpp"
#include "utilities/align.hpp"
#include "utilities/formatBuffer.hpp"
#include "utilities/macros.hpp"

#if INCLUDE_G1GC
#include "gc/g1/g1_globals.hpp"
#endif

#if INCLUDE_ZGC
#include "gc/z/shared/z_shared_globals.hpp"
#include "gc/z/zGlobals.hpp"
#endif

#if INCLUDE_SHENANDOAHGC
#include "gc/shenandoah/shenandoah_globals.hpp"
#endif

#ifdef COMPILER2
#include "opto/c2_globals.hpp"
#endif

StratumProfileConfig::Mode StratumProfileConfig::_mode = StratumProfileConfig::Off;
bool StratumProfileConfig::_initialized = false;
static int _detected_p_cores = 0;
static int _detected_total_cpus = 0;

const char* StratumProfileConfig::mode_name() {
  switch (_mode) {
    case Client: return "client";
    case Server: return "server";
    default:     return "off";
  }
}

void StratumProfileConfig::apply_pre_gc() {
  if (_initialized) {
    return;
  }
  _initialized = true;

  if (StratumProfile == nullptr || strcmp(StratumProfile, "off") == 0 || strcmp(StratumProfile, "") == 0) {
    _mode = Off;
    return;
  } else if (strcmp(StratumProfile, "client") == 0) {
    _mode = Client;
  } else if (strcmp(StratumProfile, "server") == 0) {
    _mode = Server;
  } else {
    vm_exit_during_initialization(
      err_msg("Invalid -XX:StratumProfile='%s'. Expected 'off', 'client', or 'server'.", StratumProfile));
    return;
  }

  apply_gc_ergo(_mode);
  apply_tlab_ergo(_mode);
  apply_compiler_ergo(_mode);
  apply_runtime_and_os_ergo(_mode);
}

void StratumProfileConfig::apply_gc_ergo(Mode mode) {
  const bool server = (mode == Server);

  // On hybrid CPUs (e.g., Intel 12th-15th / Core Ultra with P-cores and E-cores),
  // scale ergonomic ParallelGCThreads from P-core logical CPUs instead of total
  // logical CPUs so STW parallel GC barriers do not stall waiting on slow E-cores.
  const int total_cpus = os::active_processor_count();
  const int p_cores = os::performance_core_count();
  _detected_total_cpus = total_cpus;
  _detected_p_cores = p_cores;
  if (!UseSerialGC && p_cores > 0 && p_cores < total_cpus) {
    const uint p_u = static_cast<uint>(p_cores);
    const uint scaled_p_workers = (p_u <= 8u) ? p_u : (8u + ((p_u - 8u) * 5u) / 8u);
    uint target_gc_threads = MIN2(p_u, MAX2(scaled_p_workers, 1u));
#ifndef _LP64
    target_gc_threads = MIN2(target_gc_threads, 16u);
#endif
    FLAG_SET_ERGO_IF_DEFAULT(ParallelGCThreads, target_gc_threads);
  }

  // Prevent mod/plugin or DirectByteBuffer System.gc() from causing STW Full GCs.
  FLAG_SET_ERGO_IF_DEFAULT(ExplicitGCInvokesConcurrent, true);

#if INCLUDE_G1GC
  if (UseG1GC) {
    // Low-latency pause budget: 35ms for client frame pacing, 50ms for server ticks.
    FLAG_SET_ERGO_IF_DEFAULT(MaxGCPauseMillis, server ? 50 : 35);

    // Keep Young Gen large enough to absorb Minecraft's high short-lived allocation churn
    // (BlockPos/Vec3/packets/chunk-gen) without premature Old Gen promotion.
    const uintx target_new_min = server ? 30 : 25;
    const uintx target_new_max = 50;
    if (FLAG_IS_DEFAULT(G1NewSizePercent)) {
      FLAG_SET_ERGO(G1NewSizePercent, MIN2<uintx>(target_new_min, G1MaxNewSizePercent));
    }
    if (FLAG_IS_DEFAULT(G1MaxNewSizePercent)) {
      FLAG_SET_ERGO(G1MaxNewSizePercent, MAX2<uintx>(target_new_max, G1NewSizePercent));
    }

    // Reserve headroom and start concurrent marking earlier for chunk-gen bursts.
    FLAG_SET_ERGO_IF_DEFAULT(G1ReservePercent, server ? 20 : 15);
    FLAG_SET_ERGO_IF_DEFAULT(InitiatingHeapOccupancyPercent, server ? 25 : 30);
    FLAG_SET_ERGO_IF_DEFAULT(G1AdaptiveIHOPNumInitialSamples, 1);

    // Reclaim dense chunk-heavy Old regions and spread mixed GC work predictably.
    FLAG_SET_ERGO_IF_DEFAULT(G1MixedGCLiveThresholdPercent, 90);
    FLAG_SET_ERGO_IF_DEFAULT(G1MixedGCCountTarget, 4);
    FLAG_SET_ERGO_IF_DEFAULT(G1RSetUpdatingPauseTimePercent, 5);

    // Reduce Survivor copying ping-pong on medium-lived chunk/packet objects.
    FLAG_SET_ERGO_IF_DEFAULT(MaxTenuringThreshold, server ? 1 : 2);
    FLAG_SET_ERGO_IF_DEFAULT(SurvivorRatio, 32);
    FLAG_SET_ERGO_IF_DEFAULT(TargetSurvivorRatio, 90);

    // Raise G1 region size floor on >= 2GB heaps to avoid humongous allocations for
    // chunk/NBT/Netty buffers and increase G1's max TLAB size ceiling.
    if (FLAG_IS_DEFAULT(G1HeapRegionSize) && G1HeapRegionSize == 0) {
      if (MaxHeapSize >= 16 * G) {
        FLAG_SET_ERGO(G1HeapRegionSize, 16 * M);
      } else if (MaxHeapSize >= 6 * G) {
        FLAG_SET_ERGO(G1HeapRegionSize, 8 * M);
      } else if (MaxHeapSize >= 2 * G) {
        FLAG_SET_ERGO(G1HeapRegionSize, 4 * M);
      }
    }
  }
#endif // INCLUDE_G1GC

#if INCLUDE_ZGC
  if (UseZGC && ZGenerational) {
    // Allow larger allocation bursts (world-gen / player teleport spikes) before stalling.
    FLAG_SET_ERGO_IF_DEFAULT(ZAllocationSpikeTolerance, 3.0);

    if (server) {
      // Dedicated servers avoid uncommit/recommit page-fault latency spikes.
      FLAG_SET_ERGO_IF_DEFAULT(ZUncommit, false);
    } else {
      // Clients keep committed pages warm across gameplay pauses (30 min idle delay).
      FLAG_SET_ERGO_IF_DEFAULT(ZUncommitDelay, 1800);
    }

    // Reserve 10% soft headroom on >= 2GB heaps so ZDirector starts concurrent cycles
    // proactively before hitting hard allocation stalls even when -Xmx is explicitly set.
    if (FLAG_IS_DEFAULT(SoftMaxHeapSize) && MaxHeapSize >= 2 * G) {
      const size_t soft_max = align_down((MaxHeapSize / 10) * 9, ZGranuleSize);
      if (soft_max >= ZGranuleSize && soft_max <= MaxHeapSize) {
        FLAG_SET_ERGO(SoftMaxHeapSize, soft_max);
      }
    }
  }
#endif // INCLUDE_ZGC

#if INCLUDE_SHENANDOAHGC
  if (UseShenandoahGC) {
    // On hybrid CPUs, scale ConcGCThreads from P-core logical CPUs instead of total CPUs
    // so concurrent GC cycles do not oversubscribe slow E-cores.
    if (p_cores > 0 && p_cores < total_cpus && FLAG_IS_DEFAULT(ConcGCThreads)) {
      uint target_conc = MAX2(1u, static_cast<uint>(p_cores) / 4u);
      if (!FLAG_IS_DEFAULT(ParallelGCThreads) && ParallelGCThreads > 0) {
        target_conc = MIN2(target_conc, ParallelGCThreads);
      }
      FLAG_SET_ERGO(ConcGCThreads, target_conc);
    }

    if (server) {
      // Dedicated servers avoid uncommit/recommit page-fault jitter under steady load.
      FLAG_SET_ERGO_IF_DEFAULT(ShenandoahUncommit, false);
      // Avoid artificial tick-thread pacing stalls on dedicated servers.
      FLAG_SET_ERGO_IF_DEFAULT(ShenandoahPacing, false);
    } else {
      // Clients keep committed pages warm across gameplay pauses (30 min idle delay in ms).
      FLAG_SET_ERGO_IF_DEFAULT(ShenandoahUncommitDelay, 1800000);
      // Bound client allocation pacing delay to 2ms to protect frame pacing.
      FLAG_SET_ERGO_IF_DEFAULT(ShenandoahPacingMaxDelay, 2);
    }

    // Provide extra headroom for Minecraft chunk-load and explosion allocation spikes.
    FLAG_SET_ERGO_IF_DEFAULT(ShenandoahAllocSpikeFactor, 10);

    // Give Minecraft's high-churn young allocation rate healthy headroom in generational mode.
    if (ShenandoahGCMode != nullptr && strcmp(ShenandoahGCMode, "generational") == 0) {
      if (FLAG_IS_DEFAULT(ShenandoahMinYoungPercentage)) {
        FLAG_SET_ERGO(ShenandoahMinYoungPercentage, MIN2<uintx>(30, ShenandoahMaxYoungPercentage));
      }
    }
  }
#endif // INCLUDE_SHENANDOAHGC

  // Pre-touch heap pages on server profile (or fixed-size client heaps >= 2GB)
  // to avoid demand-zero page faults during live ticks/frames.
  if (server || (InitialHeapSize == MaxHeapSize && MaxHeapSize >= 2 * G)) {
    FLAG_SET_ERGO_IF_DEFAULT(AlwaysPreTouch, true);
  }
}

void StratumProfileConfig::apply_tlab_ergo(Mode mode) {
  // Halve TLAB refill frequency (target 25 instead of 50 refills per Young GC)
  // and keep 16KB-64KB chunk/lighting/packet arrays inside TLAB instead of spilling
  // to shared slow-path allocation.
  FLAG_SET_ERGO_IF_DEFAULT(TLABWasteTargetPercent, 2);
  FLAG_SET_ERGO_IF_DEFAULT(TLABRefillWasteFraction, 24);
  FLAG_SET_ERGO_IF_DEFAULT(TLABWasteIncrement, 16);
}

void StratumProfileConfig::apply_compiler_ergo(Mode mode) {
  const bool server = (mode == Server);

  // Size CodeCache generously for vanilla + heavy modpacks (30k-100k+ classes, Mixins, DFU).
  FLAG_SET_ERGO_IF_DEFAULT(ReservedCodeCacheSize, 512 * M);
  if (ReservedCodeCacheSize >= 128 * M) {
    FLAG_SET_ERGO_IF_DEFAULT(NonNMethodCodeHeapSize, 16 * M);
  }

  // ICStubs / InlineCacheBuffer and VM_ICBufferFull STW safepoints have been
  // completely eliminated by JDK-8322630 (lock-free CompiledICData).

  // Reduce premature CodeCache-triggered GCs and C1 throttling during modpack load.
  FLAG_SET_ERGO_IF_DEFAULT(SweeperThreshold, 25.0);
  FLAG_SET_ERGO_IF_DEFAULT(IncreaseFirstTierCompileThresholdAt, 75);

  // Allow heavily Mixin-instrumented vanilla methods (> 8000 bytecodes) to compile
  // with JIT instead of silently falling back to the interpreter.
  FLAG_SET_ERGO_IF_DEFAULT(DontCompileHugeMethods, false);

  // On desktop client CPUs with >= 8 logical cores, avoid sudden 12-thread compiler bursts
  // starving the single-threaded render thread during world join/chunk loading.
  if (!server && FLAG_IS_DEFAULT(CICompilerCount)) {
    const int cpus = os::active_processor_count();
    if (cpus >= 8) {
      const int client_compilers = clamp(cpus / 3, 4, 6);
      FLAG_SET_ERGO(CICompilerCount, client_compilers);
    }
  }

#ifdef COMPILER2
  // Pierce Mixin/Codec/wrapper call chains and keep hot leaf accessors inlined.
  FLAG_SET_ERGO_IF_DEFAULT(InlineSmallCode, 4000);
  FLAG_SET_ERGO_IF_DEFAULT(MaxInlineLevel, 20);
  FLAG_SET_ERGO_IF_DEFAULT(FreqInlineSize, 450);
  FLAG_SET_ERGO_IF_DEFAULT(LoopUnrollLimit, 100);

  // Match Minecraft's dominant 16x16x16 (4096) chunk section and 16x16 (256) column loops.
  if (FLAG_IS_DEFAULT(UseCountedLoopSafepoints)) {
    FLAG_SET_ERGO(UseCountedLoopSafepoints, true);
  }
  if (UseCountedLoopSafepoints) {
    FLAG_SET_ERGO_IF_DEFAULT(LoopStripMiningIter, 4096);
    FLAG_SET_ERGO_IF_DEFAULT(LoopStripMiningIterShortLoop, 256);
  }

  // Allow scalar replacement of larger short-lived temporary arrays (e.g. packet/chunk scratch buffers).
  FLAG_SET_ERGO_IF_DEFAULT(EliminateAllocationArraySizeLimit, 128);

  // Cache common integer IDs (block states, entity IDs, chunk indices) without boxing allocation.
  FLAG_SET_ERGO_IF_DEFAULT(AutoBoxCacheMax, server ? 4096 : 2048);
#endif // COMPILER2
}

void StratumProfileConfig::apply_runtime_and_os_ergo(Mode mode) {
  const bool server = (mode == Server);

  // Pre-size symbol and string tables for large class/identifier graphs (vanilla + mods).
  FLAG_SET_ERGO_IF_DEFAULT(SymbolTableSize, 131072);
  FLAG_SET_ERGO_IF_DEFAULT(StringTableSize, server ? 262144 : 131072);

#ifdef _WINDOWS
  // Keep 1ms OS timer resolution active across the process for accurate 50ms server ticks
  // and 60/144/240Hz client frame pacing (relies on Stratum's fixed ForceTimeHighResolution).
  FLAG_SET_ERGO_IF_DEFAULT(ForceTimeHighResolution, true);
#endif

#ifdef LINUX
  // Tighten kernel timer slack from 50us default to 1us for accurate tick/frame pacing.
  FLAG_SET_ERGO_IF_DEFAULT(TimerSlack, 1000);

  // Enable Transparent Huge Pages ergonomically on Linux servers for non-ZGC heaps
  // (silently disabled in os::large_page_init if host kernel THP is disabled).
  if (server && !UseZGC && FLAG_IS_DEFAULT(UseLargePages)) {
    FLAG_SET_ERGO_IF_DEFAULT(UseTransparentHugePages, true);
  }
#endif
}

jint StratumProfileConfig::set_default_property(const char* key, const char* value) {
  if (Arguments::get_property(key) != nullptr) {
    return JNI_OK;
  }
  char buffer[256];
  jio_snprintf(buffer, sizeof(buffer), "%s=%s", key, value);
  return Arguments::add_property(buffer) ? JNI_OK : JNI_ENOMEM;
}

jint StratumProfileConfig::apply_post_compiler() {
  if (!is_active()) {
    return JNI_OK;
  }

  // Cap per-thread NIO temporary direct buffer cache (default Long.MAX_VALUE) to prevent
  // off-heap DirectByteBuffer hoarding on chunk I/O worker pools.
  jint res = set_default_property("jdk.nio.maxCachedBufferSize", "262144");
  if (res != JNI_OK) {
    return res;
  }

  // Defer LambdaForm bytecode spinning (default 0) so one-shot DFU/Codec startup forms
  // interpret cheaply instead of defining thousands of transient hidden classes.
  res = set_default_property("java.lang.invoke.MethodHandle.COMPILE_THRESHOLD", "20");
  if (res != JNI_OK) {
    return res;
  }

  const char* gc_name = "Other";
  if (UseZGC) {
    gc_name = ZGenerational ? "GenZGC" : "ZGC";
  } else if (UseG1GC) {
    gc_name = "G1GC";
  } else if (UseShenandoahGC) {
    gc_name = "ShenandoahGC";
#if INCLUDE_SHENANDOAHGC
    if (ShenandoahGCMode != nullptr && strcmp(ShenandoahGCMode, "generational") == 0) {
      gc_name = "GenShenandoah";
    }
#endif
  }
  if (_detected_p_cores > 0 && _detected_p_cores < _detected_total_cpus) {
    log_info(stratum)("Stratum VM profile '%s' active: GC=%s MaxHeap=" SIZE_FORMAT "M "
                      "CodeCache=" SIZE_FORMAT "M CompactHeaders=%s SystemMemoryBarrier=%s HybridPcores=%d/%d",
                      mode_name(),
                      gc_name,
                      MaxHeapSize / M,
                      ReservedCodeCacheSize / M,
                      UseCompactObjectHeaders ? "on" : "off",
                      UseSystemMemoryBarrier ? "on" : "off",
                      _detected_p_cores,
                      _detected_total_cpus);
  } else {
    log_info(stratum)("Stratum VM profile '%s' active: GC=%s MaxHeap=" SIZE_FORMAT "M "
                      "CodeCache=" SIZE_FORMAT "M CompactHeaders=%s SystemMemoryBarrier=%s",
                      mode_name(),
                      gc_name,
                      MaxHeapSize / M,
                      ReservedCodeCacheSize / M,
                      UseCompactObjectHeaders ? "on" : "off",
                      UseSystemMemoryBarrier ? "on" : "off");
  }

  return JNI_OK;
}
