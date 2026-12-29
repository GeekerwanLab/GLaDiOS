# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
# Appended after the verified scheduling and feedback configuration.
if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  function(gladios_link_translator)
    if(TARGET arm64ecfex)
      # Keep the hybrid ABI boundary outside the LTO unit.
      set(module arm64ecfex)
      set(linked Interface/IR/IRDumper.cpp Interface/IR/Passes/RegisterAllocationPass.cpp)
    elseif(TARGET wow64fex)
      set(module wow64fex)
      get_target_property(linked FEXCore_object SOURCES)
      list(REMOVE_ITEM linked
        Interface/Core/DiskCache.cpp
        Interface/Core/Interpreter/Fallbacks/InterpreterFallbacks.cpp
        Utils/FPState.cpp)
    else()
      message(FATAL_ERROR "No Windows translator target")
    endif()
    list(TRANSFORM linked PREPEND "${CMAKE_SOURCE_DIR}/FEXCore/Source/")
    set_property(SOURCE ${linked} TARGET_DIRECTORY FEXCore_object APPEND PROPERTY COMPILE_OPTIONS -flto=full)
    target_link_options(${module} PRIVATE "-Wl,--lto-O3,--lto-CGO2,--threads=2,--thinlto-jobs=2")
  endfunction()
  cmake_language(DEFER CALL gladios_link_translator)
endif()
