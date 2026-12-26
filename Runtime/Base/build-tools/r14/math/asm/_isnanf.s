# Unsigned magnitude never exceeds INT_MAX. Subtract and take sign.
movd %xmm0, %edx
andl $0x7fffffff, %edx
movl $0x7f800000, %eax
subl %edx, %eax
shrl $31, %eax
ret
