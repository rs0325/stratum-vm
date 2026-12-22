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

#ifndef OS_WINDOWS_WAITBARRIER_WINDOWS_HPP
#define OS_WINDOWS_WAITBARRIER_WINDOWS_HPP

#include "memory/allocation.hpp"
#include "utilities/globalDefinitions.hpp"

class GenericWaitBarrier;

class WindowsWaitBarrier : public CHeapObj<mtInternal> {
  volatile int _futex_barrier;
  GenericWaitBarrier* _fallback;

  NONCOPYABLE(WindowsWaitBarrier);

 public:
  WindowsWaitBarrier();
  ~WindowsWaitBarrier();

  const char* description();

  void arm(int barrier_tag);
  void disarm();
  void wait(int barrier_tag);
};

#endif // OS_WINDOWS_WAITBARRIER_WINDOWS_HPP
