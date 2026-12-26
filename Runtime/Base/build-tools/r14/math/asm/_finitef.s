# The exponent is in bits 14..7 of the high word.
pextrw $1, %xmm0, %eax
andl $0x7f80, %eax
subl $0x7f80, %eax
shrl $31, %eax
ret
