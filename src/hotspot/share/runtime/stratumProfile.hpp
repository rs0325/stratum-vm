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

#ifndef SHARE_RUNTIME_STRATUMPROFILE_HPP
#define SHARE_RUNTIME_STRATUMPROFILE_HPP

#include "memory/allStatic.hpp"
#include "utilities/globalDefinitions.hpp"

class StratumProfileConfig : public AllStatic {
 public:
  enum Mode {
    Off,
    Client,
    Server
  };

 private:
  static Mode _mode;
  static bool _initialized;

  static void apply_gc_ergo(Mode mode);
  static void apply_tlab_ergo(Mode mode);
  static void apply_compiler_ergo(Mode mode);
  static void apply_runtime_and_os_ergo(Mode mode);
  static jint set_default_property(const char* key, const char* value);

 public:
  static Mode mode() { return _mode; }
  static bool is_active() { return _mode != Off; }
  static bool is_client() { return _mode == Client; }
  static bool is_server() { return _mode == Server; }
  static const char* mode_name();

  // Called in Arguments::apply_ergo() after GC selection and set_heap_size(),
  // before GCConfig::arguments()->initialize() and CompilerConfig::ergo_initialize().
  static void apply_pre_gc();

  // Called in Arguments::apply_ergo() after CompilerConfig::ergo_initialize()
  // and before set_aggressive_opts_flags().
  static jint apply_post_compiler();
};

#endif // SHARE_RUNTIME_STRATUMPROFILE_HPP
