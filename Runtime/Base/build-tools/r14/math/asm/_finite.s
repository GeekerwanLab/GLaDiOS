# High 16 bits contain sign, all exponent bits and 4 fraction bits.
# Subtracting 0x7ff0 from the masked exponent gives zero or a negative int.
pextrw $3, %xmm0, %eax
andl $0x7ff0, %eax
subl $0x7ff0, %eax
shrl $31, %eax
ret
