# Wine dlls/msvcrt/math.c. Use integer bits, including for sNaNs.
movq %xmm0, %rdx
movq %rdx, %rcx
shrq $52, %rcx
andl $2047, %ecx
subl $1, %ecx
cmpl $2045, %ecx
ja 1f
# Signed finite normal.
movl $256, %eax
movl $8, %ecx
testq %rdx, %rdx
cmovsl %ecx, %eax
ret
1:
testl %ecx, %ecx
jns 2f
# Zero or subnormal. Sign goes in bit 63, discarded for zero check.
movq %rdx, %rcx
addq %rcx, %rcx
jz 3f
movl $128, %eax
movl $16, %ecx
testq %rdx, %rdx
cmovsl %ecx, %eax
ret
3:
movl $64, %eax
movl $32, %ecx
testq %rdx, %rdx
cmovsl %ecx, %eax
ret
2:
# Infinity or NaN. Move the NaN quiet bit to the top.
movq %rdx, %rax
shlq $12, %rax
jz 4f
shrq $63, %rax
addl $1, %eax
ret
4:
movl $512, %eax
movl $4, %ecx
testq %rdx, %rdx
cmovsl %ecx, %eax
ret
