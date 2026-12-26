// SPDX-License-Identifier: GPL-3.0-only
// A programmatic framework check. No game data or SDK assemblies are embedded.
.assembly extern mscorlib {
 .publickeytoken = (B7 7A 5C 56 19 34 E0 89)
 .ver 4:0:0:0
}
.assembly Mini {.ver 1:0:0:0}
.module Mini.dll
.class public auto ansi abstract sealed Record extends [mscorlib]System.Object {
 // A heap array held only on the interpreter stack must survive a collection
 // plus enough allocations in another method to reuse a dead array's slot.
 .method private hidebysig static void Allocate() cil managed noinlining {
  .maxstack 3
  .locals init (int32)
  call void [mscorlib]System.GC::Collect()
  ldc.i4.0
  stloc.0
 Loop:
  ldc.i4.s 48
  newarr [mscorlib]System.Int32
  call void [mscorlib]System.GC::KeepAlive(object)
  ldloc.0
  ldc.i4.1
  add
  dup
  stloc.0
  ldc.i4 512
  blt Loop
  ret
 }
 .method private hidebysig static bool CheckRoots() cil managed noinlining {
  .maxstack 3
  .locals init (int32[], int32)
  ldc.i4.s 48
  newarr [mscorlib]System.Int32
  stloc.0
  ldloc.0
  ldc.i4.s 19
  ldc.i4 82103
  stelem.i4
  ldc.i4.0
  stloc.1
 Repeat:
  call void Record::Allocate()
  ldloc.0
  ldc.i4.s 19
  ldelem.i4
  ldc.i4 82103
  bne.un Stale
  ldloc.1
  ldc.i4.1
  add
  dup
  stloc.1
  ldc.i4.s 13
  blt Repeat
  ldc.i4.1
  ret
 Stale:
  ldc.i4.0
  ret
 }
 // Path.InvalidPathChars is a public legacy array. Changing it in this
 // temporary process must neither forbid a legal name nor permit NUL.
 .method private hidebysig static bool CheckUnixPaths() cil managed noinlining {
  .maxstack 3
  .locals init (char[], bool)
  ldsfld char[] [mscorlib]System.IO.Path::InvalidPathChars
  stloc.0
  ldloc.0
  ldlen
  conv.i4
  ldc.i4.1
  bne.un InvalidTable
  ldloc.0
  ldc.i4.0
  ldelem.u2
  brtrue InvalidTable
  .try {
   ldloc.0
   ldc.i4.0
   ldc.i4.s 120
   stelem.i2
   ldstr "unit"
   ldstr "x"
   call string [mscorlib]System.IO.Path::Combine(string, string)
   ldstr "unit/x"
   call bool [mscorlib]System.String::op_Equality(string, string)
   brtrue CheckFile
   leave Done
  CheckFile:
   ldstr "unit/sub/x.dat"
   call string [mscorlib]System.IO.Path::GetFileName(string)
   ldstr "x.dat"
   call bool [mscorlib]System.String::op_Equality(string, string)
   brtrue CheckExtension
   leave Done
  CheckExtension:
   ldstr "unit/sub.x/file"
   call string [mscorlib]System.IO.Path::GetExtension(string)
   ldstr ""
   call bool [mscorlib]System.String::op_Equality(string, string)
   brtrue CheckNul
   leave Done
  CheckNul:
   .try {
    ldstr "unit"
    ldstr bytearray (61 00 00 00 62 00)
    call string [mscorlib]System.IO.Path::Combine(string, string)
    pop
    leave Done
   } catch [mscorlib]System.ArgumentException {
    pop
    ldc.i4.1
    stloc.1
    leave Done
   }
  } finally {
   ldloc.0
   ldc.i4.0
   ldc.i4.0
   stelem.i2
   endfinally
  }
 Done:
  ldloc.1
  ret
 InvalidTable:
  ldc.i4.0
  ret
 }
 .method public hidebysig static class [mscorlib]System.Reflection.Assembly OnResolve(object source, class [mscorlib]System.ResolveEventArgs args) cil managed {
  .maxstack 1
  ldnull
  ret
 }
 .method public hidebysig static int32 Add(int32 a,int32 b) cil managed {
  .maxstack 4
  .locals init (string, class [mscorlib]System.Reflection.Assembly, class [mscorlib]System.Type[], int32, valuetype [mscorlib]System.ReadOnlySpan`1<int32>, valuetype [mscorlib]System.Runtime.InteropServices.GCHandle)
  call bool Record::CheckRoots()
  brtrue GoodRoots
  ldc.i4.m1
  ret
 GoodRoots:
  call bool Record::CheckUnixPaths()
  brtrue GoodPaths
  ldc.i4.m1
  ret
 GoodPaths:
  ldloca.s 4
  ldc.i4.1
  newarr [mscorlib]System.Int32
  call instance void valuetype [mscorlib]System.ReadOnlySpan`1<int32>::.ctor(!0[])
  ldloca.s 4
  call instance !0& modreq([mscorlib]System.Runtime.InteropServices.InAttribute) valuetype [mscorlib]System.ReadOnlySpan`1<int32>::GetPinnableReference()
  pop
  ldloca.s 4
  ldc.i4.0
  call instance !0& modreq([mscorlib]System.Runtime.InteropServices.InAttribute) valuetype [mscorlib]System.ReadOnlySpan`1<int32>::get_Item(int32)
  ldind.i4
  pop
  call class [mscorlib]System.AppDomain [mscorlib]System.AppDomain::get_CurrentDomain()
  ldnull
  ldftn class [mscorlib]System.Reflection.Assembly Record::OnResolve(object,class [mscorlib]System.ResolveEventArgs)
  newobj instance void [mscorlib]System.ResolveEventHandler::.ctor(object,native int)
  callvirt instance void [mscorlib]System.AppDomain::add_AssemblyResolve(class [mscorlib]System.ResolveEventHandler)
  ldstr "tracked"
  call valuetype [mscorlib]System.Runtime.InteropServices.GCHandle [mscorlib]System.Runtime.InteropServices.GCHandle::Alloc(object)
  stloc.s 5
  ldloca.s 5
  call instance object [mscorlib]System.Runtime.InteropServices.GCHandle::get_Target()
  ldstr "tracked"
  beq GoodHandle
  ldc.i4.m1
  ret
 GoodHandle:
  ldloca.s 5
  call instance void [mscorlib]System.Runtime.InteropServices.GCHandle::Free()
  ldstr " test "
  ldstr "hello"
  call string [mscorlib]System.String::Concat(string,string)
  callvirt instance string [mscorlib]System.String::Trim()
  callvirt instance string [mscorlib]System.String::ToUpperInvariant()
  stloc.0
  call class [mscorlib]System.Reflection.Assembly [mscorlib]System.Reflection.Assembly::GetExecutingAssembly()
  stloc.1
  ldloc.1
  callvirt instance class [mscorlib]System.Type[] [mscorlib]System.Reflection.Assembly::GetTypes()
  stloc.2
  ldloc.2
  ldlen
  conv.i4
  stloc.3
  ldloc.0
  callvirt instance int32 [mscorlib]System.String::get_Length()
  ldloc.3
  add
  ldarg.0
  add
  ldarg.1
  add
  ret
 }
}

.class public auto ansi abstract sealed FailingRecord extends [mscorlib]System.Object {
 .method private specialname rtspecialname static void .cctor() cil managed {
  .maxstack 1
  ldstr "Synthetic missing method"
  newobj instance void [mscorlib]System.MissingMethodException::.ctor(string)
  throw
 }
 .method public hidebysig static int32 Add(int32 a,int32 b) cil managed {
  .maxstack 2
  ldarg.0
  ldarg.1
  add
  ret
 }
}
