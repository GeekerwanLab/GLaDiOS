# Wine dlls/msvcrt/math.c. Use integer bits, including for sNaNs.
movd %xmm0, %edx
movl %edx, %ecx
shrl $23, %ecx
andl $255, %ecx
subl $1, %ecx
cmpl $253, %ecx
ja 1f
# Signed finite normal.
movl $256, %eax
movl $8, %ecx
testl %edx, %edx
cmovsl %ecx, %eax
ret
1:
testl %ecx, %ecx
jns 2f
# Zero or subnormal. Sign goes in bit 31, discarded for zero check.
movl %edx, %ecx
addl %ecx, %ecx
jz 3f
movl $128, %eax
movl $16, %ecx
testl %edx, %edx
cmovsl %ecx, %eax
ret
3:
movl $64, %eax
movl $32, %ecx
testl %edx, %edx
cmovsl %ecx, %eax
ret
2:
# Infinity or NaN. Move the NaN quiet bit to the top.
movl %edx, %eax
shll $9, %eax
jz 4f
shrl $31, %eax
addl $1, %eax
ret
4:
movl $512, %eax
movl $4, %ecx
testl %edx, %edx
cmovsl %ecx, %eax
ret
