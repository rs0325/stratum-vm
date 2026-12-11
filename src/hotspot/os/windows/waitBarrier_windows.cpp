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
 *
 * You should have received a copy of the GNU General Public License version
 * 2 along with this work; if not, write to the Free Software Foundation,
 * Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301 USA.
 */

#include "precompiled.hpp"
#include "runtime/atomic.hpp"
#include "runtime/orderAccess.hpp"
#include "utilities/debug.hpp"
#include "utilities/waitBarrier_generic.hpp"
#include "waitBarrier_windows.hpp"

#include <windows.h>

// Resolve WaitOnAddress / WakeByAddressAll dynamically at runtime so we have
// zero extra import library dependency (no Synchronization.lib) and compile
// cleanly regardless of _WIN32_WINNT, falling back to GenericWaitBarrier if
// unavailable (pre-Windows 8).
typedef BOOL (WINAPI *WaitOnAddressFn)(
    volatile VOID* Address,
    PVOID CompareAddress,
    SIZE_T AddressSize,
    DWORD dwMilliseconds);
typedef VOID (WINAPI *WakeByAddressAllFn)(PVOID Address);

static INIT_ONCE _wait_on_address_init_once = INIT_ONCE_STATIC_INIT;
static WaitOnAddressFn _WaitOnAddress = nullptr;
static WakeByAddressAllFn _WakeByAddressAll = nullptr;

static BOOL CALLBACK init_wait_on_address(PINIT_ONCE, PVOID, PVOID*) {
  HMODULE hmod = ::GetModuleHandleW(L"api-ms-win-core-synch-l1-2-0.dll");
  if (hmod != nullptr) {
    _WaitOnAddress = reinterpret_cast<WaitOnAddressFn>(
        ::GetProcAddress(hmod, "WaitOnAddress"));
    _WakeByAddressAll = reinterpret_cast<WakeByAddressAllFn>(
        ::GetProcAddress(hmod, "WakeByAddressAll"));
  }
  if (_WaitOnAddress == nullptr || _WakeByAddressAll == nullptr) {
    _WaitOnAddress = nullptr;
    _WakeByAddressAll = nullptr;
    hmod = ::GetModuleHandleW(L"kernelbase.dll");
    if (hmod != nullptr) {
      _WaitOnAddress = reinterpret_cast<WaitOnAddressFn>(
          ::GetProcAddress(hmod, "WaitOnAddress"));
      _WakeByAddressAll = reinterpret_cast<WakeByAddressAllFn>(
          ::GetProcAddress(hmod, "WakeByAddressAll"));
    }
  }
  if (_WaitOnAddress == nullptr || _WakeByAddressAll == nullptr) {
    _WaitOnAddress = nullptr;
    _WakeByAddressAll = nullptr;
  }
  return TRUE;
}

WindowsWaitBarrier::WindowsWaitBarrier()
  : _futex_barrier(0),
    _fallback(nullptr) {
  static_assert(sizeof(_futex_barrier) == 4, "WaitOnAddress expects a 4-byte int");
  ::InitOnceExecuteOnce(&_wait_on_address_init_once, init_wait_on_address, nullptr, nullptr);
  if (_WaitOnAddress == nullptr || _WakeByAddressAll == nullptr) {
    _fallback = new GenericWaitBarrier();
  }
}

WindowsWaitBarrier::~WindowsWaitBarrier() {
  delete _fallback;
}

const char* WindowsWaitBarrier::description() {
  if (_fallback != nullptr) {
    return _fallback->description();
  }
  return "WaitOnAddress";
}

void WindowsWaitBarrier::arm(int barrier_tag) {
  if (_fallback != nullptr) {
    _fallback->arm(barrier_tag);
    return;
  }
  assert(barrier_tag != 0, "Pre arm: Should be arming with armed value");
  assert(Atomic::load(&_futex_barrier) == 0,
         "Pre arm: Should not be already armed: _futex_barrier=%d",
         Atomic::load(&_futex_barrier));
  // Release prior writes and provide the API-required trailing fence before
  // the owner publishes barrier_tag.
  Atomic::release_store_fence(&_futex_barrier, barrier_tag);
}

void WindowsWaitBarrier::disarm() {
  if (_fallback != nullptr) {
    _fallback->disarm();
    return;
  }
  assert(Atomic::load(&_futex_barrier) != 0, "Pre disarm: Should be armed/non-zero.");
  // Store 0 with release + full fence before WakeByAddressAll inspects the
  // process-global WaitOnAddress hash table so no waiter can miss the disarm.
  Atomic::release_store_fence(&_futex_barrier, 0);
  _WakeByAddressAll(const_cast<int*>(&_futex_barrier));
  // Provide the API-required trailing fence even on WakeByAddressAll's
  // user-mode fast path (when no waiters are queued).
  OrderAccess::fence();
}

void WindowsWaitBarrier::wait(int barrier_tag) {
  if (_fallback != nullptr) {
    _fallback->wait(barrier_tag);
    return;
  }
  assert(barrier_tag != 0, "Trying to wait on disarmed value");
  if (barrier_tag == 0 ||
      Atomic::load_acquire(&_futex_barrier) != barrier_tag) {
    OrderAccess::fence();
    return;
  }
  int expected = barrier_tag;
  do {
    BOOL ok = _WaitOnAddress(&_futex_barrier, &expected, sizeof(expected), INFINITE);
    if (!ok) {
      DWORD err = ::GetLastError();
      guarantee(err == ERROR_TIMEOUT, "WaitOnAddress failed: error=%lu", err);
    }
    // Re-check against barrier_tag to guard against spurious wakeups.
  } while (Atomic::load_acquire(&_futex_barrier) == barrier_tag);
  // API specifies wait() must provide a trailing fence.
  OrderAccess::fence();
}
