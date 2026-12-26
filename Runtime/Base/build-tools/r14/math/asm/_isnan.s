# unsigned ((x << 1) > (positive_infinity << 1)).
movq %xmm0, %rdx
movabsq $0xffe0000000000000, %rcx
addq %rdx, %rdx
xorl %eax, %eax
cmpq %rdx, %rcx
setb %al
ret
