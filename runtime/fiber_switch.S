/*
 * fiber_switch.S — Low-level callee-saved register save, fiber context swap,
 * and stack-copy restore for zero-trampoline call/cc.
 */

#if defined(__APPLE__)
#define npl_fiber_save_regs_ret _npl_fiber_save_regs_ret
#define npl_fiber_swap _npl_fiber_swap
#define npl_fiber_restore_stack_and_jump _npl_fiber_restore_stack_and_jump
#define npl_fiber_trampoline_entry _npl_fiber_trampoline_entry
#define npl_fiber_entry_c _npl_fiber_entry_c
#endif

#if defined(__x86_64__) && !defined(_WIN32)
.text

/* int npl_fiber_save_regs_ret(NplFiberRegs *regs)
 * Saves callee-saved registers + caller rsp/rip. Returns 0 on initial call;
 * npl_fiber_restore_stack_and_jump returns 1 to the saved rip. */
.globl npl_fiber_save_regs_ret
#if defined(__linux__)
.type npl_fiber_save_regs_ret, @function
#endif
npl_fiber_save_regs_ret:
    movq %rbx, 0(%rdi)
    movq %rbp, 8(%rdi)
    movq %r12, 16(%rdi)
    movq %r13, 24(%rdi)
    movq %r14, 32(%rdi)
    movq %r15, 40(%rdi)
    leaq 8(%rsp), %rax
    movq %rax, 48(%rdi)
    movq 0(%rsp), %rax
    movq %rax, 56(%rdi)
    xorl %eax, %eax
    ret

/* void npl_fiber_swap(NplFiberRegs *from, const NplFiberRegs *to) */
.globl npl_fiber_swap
#if defined(__linux__)
.type npl_fiber_swap, @function
#endif
npl_fiber_swap:
    movq %rbx, 0(%rdi)
    movq %rbp, 8(%rdi)
    movq %r12, 16(%rdi)
    movq %r13, 24(%rdi)
    movq %r14, 32(%rdi)
    movq %r15, 40(%rdi)
    leaq 8(%rsp), %rax
    movq %rax, 48(%rdi)
    movq 0(%rsp), %rax
    movq %rax, 56(%rdi)

    movq 0(%rsi), %rbx
    movq 8(%rsi), %rbp
    movq 16(%rsi), %r12
    movq 24(%rsi), %r13
    movq 32(%rsi), %r14
    movq 40(%rsi), %r15
    movq 48(%rsi), %rsp
    movq 56(%rsi), %rax
    jmp *%rax

/* void npl_fiber_restore_stack_and_jump(void *dst_sp, const void *src,
 *                                       size_t bytes, const NplFiberRegs *regs)
 * rdi = dst_sp, rsi = src, rdx = bytes, rcx = regs */
.globl npl_fiber_restore_stack_and_jump
#if defined(__linux__)
.type npl_fiber_restore_stack_and_jump, @function
#endif
npl_fiber_restore_stack_and_jump:
    movq %rcx, %r9
    movq %rdi, %rsp
    movq %rdx, %rcx
    cld
    rep movsb

    movq 0(%r9), %rbx
    movq 8(%r9), %rbp
    movq 16(%r9), %r12
    movq 24(%r9), %r13
    movq 32(%r9), %r14
    movq 40(%r9), %r15
    movq 48(%r9), %rsp
    movl $1, %eax
    jmp *56(%r9)

/* Entry point for a fresh fiber: rsp is 16-byte aligned before call. */
.globl npl_fiber_trampoline_entry
#if defined(__linux__)
.type npl_fiber_trampoline_entry, @function
#endif
npl_fiber_trampoline_entry:
    andq $-16, %rsp
    call npl_fiber_entry_c
    ud2

#if defined(__linux__)
.section .note.GNU-stack,"",@progbits
#endif

#elif defined(__x86_64__) && defined(_WIN32)
.text

.globl npl_fiber_save_regs_ret
npl_fiber_save_regs_ret:
    movq %rbx, 0(%rcx)
    movq %rbp, 8(%rcx)
    movq %rdi, 16(%rcx)
    movq %rsi, 24(%rcx)
    movq %r12, 32(%rcx)
    movq %r13, 40(%rcx)
    movq %r14, 48(%rcx)
    movq %r15, 56(%rcx)
    leaq 8(%rsp), %rax
    movq %rax, 64(%rcx)
    movq 0(%rsp), %rax
    movq %rax, 72(%rcx)
    movdqu %xmm6,  80(%rcx)
    movdqu %xmm7,  96(%rcx)
    movdqu %xmm8,  112(%rcx)
    movdqu %xmm9,  128(%rcx)
    movdqu %xmm10, 144(%rcx)
    movdqu %xmm11, 160(%rcx)
    movdqu %xmm12, 176(%rcx)
    movdqu %xmm13, 192(%rcx)
    movdqu %xmm14, 208(%rcx)
    movdqu %xmm15, 224(%rcx)
    xorl %eax, %eax
    ret

.globl npl_fiber_swap
npl_fiber_swap:
    movq %rbx, 0(%rcx)
    movq %rbp, 8(%rcx)
    movq %rdi, 16(%rcx)
    movq %rsi, 24(%rcx)
    movq %r12, 32(%rcx)
    movq %r13, 40(%rcx)
    movq %r14, 48(%rcx)
    movq %r15, 56(%rcx)
    leaq 8(%rsp), %rax
    movq %rax, 64(%rcx)
    movq 0(%rsp), %rax
    movq %rax, 72(%rcx)
    movdqu %xmm6,  80(%rcx)
    movdqu %xmm7,  96(%rcx)
    movdqu %xmm8,  112(%rcx)
    movdqu %xmm9,  128(%rcx)
    movdqu %xmm10, 144(%rcx)
    movdqu %xmm11, 160(%rcx)
    movdqu %xmm12, 176(%rcx)
    movdqu %xmm13, 192(%rcx)
    movdqu %xmm14, 208(%rcx)
    movdqu %xmm15, 224(%rcx)

    movq 0(%rdx), %rbx
    movq 8(%rdx), %rbp
    movq 16(%rdx), %rdi
    movq 24(%rdx), %rsi
    movq 32(%rdx), %r12
    movq 40(%rdx), %r13
    movq 48(%rdx), %r14
    movq 56(%rdx), %r15
    movdqu 80(%rdx),  %xmm6
    movdqu 96(%rdx),  %xmm7
    movdqu 112(%rdx), %xmm8
    movdqu 128(%rdx), %xmm9
    movdqu 144(%rdx), %xmm10
    movdqu 160(%rdx), %xmm11
    movdqu 176(%rdx), %xmm12
    movdqu 192(%rdx), %xmm13
    movdqu 208(%rdx), %xmm14
    movdqu 224(%rdx), %xmm15
    movq 64(%rdx), %rsp
    movq 72(%rdx), %rax
    jmp *%rax

/* rcx = dst_sp, rdx = src, r8 = bytes, r9 = regs */
.globl npl_fiber_restore_stack_and_jump
npl_fiber_restore_stack_and_jump:
    movq %rcx, %rsp
    movq %rcx, %rdi
    movq %rdx, %rsi
    movq %r8, %rcx
    cld
    rep movsb

    movq 0(%r9), %rbx
    movq 8(%r9), %rbp
    movq 16(%r9), %rdi
    movq 24(%r9), %rsi
    movq 32(%r9), %r12
    movq 40(%r9), %r13
    movq 48(%r9), %r14
    movq 56(%r9), %r15
    movdqu 80(%r9),  %xmm6
    movdqu 96(%r9),  %xmm7
    movdqu 112(%r9), %xmm8
    movdqu 128(%r9), %xmm9
    movdqu 144(%r9), %xmm10
    movdqu 160(%r9), %xmm11
    movdqu 176(%r9), %xmm12
    movdqu 192(%r9), %xmm13
    movdqu 208(%r9), %xmm14
    movdqu 224(%r9), %xmm15
    movq 64(%r9), %rsp
    movl $1, %eax
    jmp *72(%r9)

.globl npl_fiber_trampoline_entry
npl_fiber_trampoline_entry:
    andq $-16, %rsp
    subq $32, %rsp
    call npl_fiber_entry_c
    ud2

#elif defined(__aarch64__)
.text
.align 2

.globl npl_fiber_save_regs_ret
npl_fiber_save_regs_ret:
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    mov x9, sp
    stp x29, x9, [x0, #80]
    str x30, [x0, #96]
    stp d8, d9, [x0, #104]
    stp d10, d11, [x0, #120]
    stp d12, d13, [x0, #136]
    stp d14, d15, [x0, #152]
    mov w0, #0
    ret

.globl npl_fiber_swap
npl_fiber_swap:
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    mov x9, sp
    stp x29, x9, [x0, #80]
    str x30, [x0, #96]
    stp d8, d9, [x0, #104]
    stp d10, d11, [x0, #120]
    stp d12, d13, [x0, #136]
    stp d14, d15, [x0, #152]

    ldp x19, x20, [x1, #0]
    ldp x21, x22, [x1, #16]
    ldp x23, x24, [x1, #32]
    ldp x25, x26, [x1, #48]
    ldp x27, x28, [x1, #64]
    ldp x29, x9, [x1, #80]
    mov sp, x9
    ldr x30, [x1, #96]
    ldp d8, d9, [x1, #104]
    ldp d10, d11, [x1, #120]
    ldp d12, d13, [x1, #136]
    ldp d14, d15, [x1, #152]
    ret

.globl npl_fiber_restore_stack_and_jump
npl_fiber_restore_stack_and_jump:
    mov sp, x0
    mov x9, x0
    mov x10, x1
    mov x11, x2
1:
    cbz x11, 2f
    ldrb w12, [x10], #1
    strb w12, [x9], #1
    sub x11, x11, #1
    b 1b
2:
    ldp x19, x20, [x3, #0]
    ldp x21, x22, [x3, #16]
    ldp x23, x24, [x3, #32]
    ldp x25, x26, [x3, #48]
    ldp x27, x28, [x3, #64]
    ldp x29, x9, [x3, #80]
    mov sp, x9
    ldr x30, [x3, #96]
    ldp d8, d9, [x3, #104]
    ldp d10, d11, [x3, #120]
    ldp d12, d13, [x3, #136]
    ldp d14, d15, [x3, #152]
    mov w0, #1
    ret

.globl npl_fiber_trampoline_entry
npl_fiber_trampoline_entry:
    bl npl_fiber_entry_c
    brk #0
#endif
