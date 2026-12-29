# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
# Extend the two ARM64EC sources selected by lto.cmake. Keep its linker options.
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  function(gladios_extend_arm64ec_lto)
    if(NOT TARGET arm64ecfex)
      return()
    endif()
    get_target_property(extra FEXCore_object SOURCES)
    # Seven native objects preserve the ordered imports and assembly boundaries.
    list(REMOVE_ITEM extra
      Common/JitSymbols.cpp
      Interface/Core/DiskCache.cpp
      Interface/Core/Core.cpp
      Interface/Core/Interpreter/Fallbacks/InterpreterFallbacks.cpp
      Utils/FPState.cpp
      Utils/LongJump.cpp
      Utils/Telemetry.cpp)
    list(REMOVE_ITEM extra Interface/IR/IRDumper.cpp Interface/IR/Passes/RegisterAllocationPass.cpp)
    list(TRANSFORM extra PREPEND "${CMAKE_SOURCE_DIR}/FEXCore/Source/")
    set_property(SOURCE ${extra} TARGET_DIRECTORY FEXCore_object APPEND PROPERTY COMPILE_OPTIONS -flto=full)
  endfunction()
  cmake_language(DEFER CALL gladios_extend_arm64ec_lto)
endif()
