"""Explicit build inputs. Never traverse a build directory for files to upload."""
FILES = (
    "app/Madeira/libavcodec.a",
    "app/Madeira/libavformat.a",
    "app/Madeira/libavutil.a",
    "app/Madeira/libdxmt_combined.a",
    "app/Madeira/libmadeira_rppairing.a",
    "app/Madeira/libntdll_unix.a",
    "app/Madeira/libswresample.a",
    "app/Madeira/libwin32u_unix.a",
    "app/Madeira/libwineserver.a",
    "FEX/build-ios/External/SoftFloat-3e/libsoftfloat_3e.a",
    "FEX/build-ios/External/cephes/libcephes_128bit.a",
    "FEX/build-ios/External/fmt/libfmt.a",
    "FEX/build-ios/External/range-v3/include/range/v3/version.hpp",
    "FEX/build-ios/External/xxhash/cmake_unofficial/libxxhash.a",
    "FEX/build-ios/FEXCore/Source/libFEXCore.a",
    "FEX/build-ios/FEXCore/Source/libFEXCore_Base.a",
    "FEX/build-ios/FEXCore/Source/libJemallocLibs.a",
    "FEX/build-ios/generated/git_version.h",
    "FEX/build-ios/include/FEXCore/Config/ConfigOptions.inl",
    "FEX/build-ios/include/FEXCore/Config/ConfigValues.inl",
    "FEX/build-ios/include/FEXCore/IR/IRDefines.inc",
    "FEX/build-ios/include/FEXCore/IR/IRDefines_Dispatch.inc",
)


GRAPHICS = ("iDeckRuntime/madeira_d3d12.dll", "iDeckRuntime/nvngx.dll")
