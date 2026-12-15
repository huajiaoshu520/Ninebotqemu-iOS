/*
 * Tiny Code Interpreter for QEMU
 *
 * Copyright (c) 2009, 2011, 2016 Stefan Weil
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <http://www.gnu.org/licenses/>.
 */

#include "qemu/osdep.h"
#include "tcg/tcg.h"
#include "tcg/helper-info.h"
#include "tcg/tcg-ldst.h"
#include "disas/dis-asm.h"
#include "tcg-has.h"
#include <ffi.h>


#define ctpop_tr    glue(ctpop, TCG_TARGET_REG_BITS)
#define deposit_tr  glue(deposit, TCG_TARGET_REG_BITS)
#define extract_tr  glue(extract, TCG_TARGET_REG_BITS)
#define sextract_tr glue(sextract, TCG_TARGET_REG_BITS)

/*
 * Enable TCI assertions only when debugging TCG (and without NDEBUG defined).
 * Without assertions, the interpreter runs much faster.
 */
#if defined(CONFIG_DEBUG_TCG)
# define tci_assert(cond) assert(cond)
#else
# define tci_assert(cond) ((void)(cond))
#endif

__thread uintptr_t tci_tb_ptr;

static void tci_write_reg64(tcg_target_ulong *regs, uint32_t high_index,
                            uint32_t low_index, uint64_t value)
{
    regs[low_index] = (uint32_t)value;
    regs[high_index] = value >> 32;
}

/* Create a 64 bit value from two 32 bit values. */
static uint64_t tci_uint64(uint32_t high, uint32_t low)
{
    return ((uint64_t)high << 32) + low;
}

/*
 * Load sets of arguments all at once.  The naming convention is:
 *   tci_args_<arguments>
 * where arguments is a sequence of
 *
 *   b = immediate (bit position)
 *   c = condition (TCGCond)
 *   i = immediate (uint32_t)
 *   I = immediate (tcg_target_ulong)
 *   l = label or pointer
 *   m = immediate (MemOpIdx)
 *   n = immediate (call return length)
 *   r = register
 *   s = signed ldst offset
 */

static void tci_args_l(uint32_t insn, const void *tb_ptr, void **l0)
{
    int diff = sextract32(insn, 12, 20);
    *l0 = diff ? (void *)tb_ptr + diff : NULL;
}

static void tci_args_r(uint32_t insn, TCGReg *r0)
{
    *r0 = extract32(insn, 8, 4);
}

static void tci_args_nl(uint32_t insn, const void *tb_ptr,
                        uint8_t *n0, void **l1)
{
    *n0 = extract32(insn, 8, 4);
    *l1 = sextract32(insn, 12, 20) + (void *)tb_ptr;
}

static void tci_args_rl(uint32_t insn, const void *tb_ptr,
                        TCGReg *r0, void **l1)
{
    *r0 = extract32(insn, 8, 4);
    *l1 = sextract32(insn, 12, 20) + (void *)tb_ptr;
}

static void tci_args_rr(uint32_t insn, TCGReg *r0, TCGReg *r1)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
}

static void tci_args_ri(uint32_t insn, TCGReg *r0, tcg_target_ulong *i1)
{
    *r0 = extract32(insn, 8, 4);
    *i1 = sextract32(insn, 12, 20);
}

static void tci_args_rrm(uint32_t insn, TCGReg *r0,
                         TCGReg *r1, MemOpIdx *m2)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *m2 = extract32(insn, 16, 16);
}

static void tci_args_rrr(uint32_t insn, TCGReg *r0, TCGReg *r1, TCGReg *r2)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *r2 = extract32(insn, 16, 4);
}

static void tci_args_rrs(uint32_t insn, TCGReg *r0, TCGReg *r1, int32_t *i2)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *i2 = sextract32(insn, 16, 16);
}

static void tci_args_rrbb(uint32_t insn, TCGReg *r0, TCGReg *r1,
                          uint8_t *i2, uint8_t *i3)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *i2 = extract32(insn, 16, 6);
    *i3 = extract32(insn, 22, 6);
}

static void tci_args_rrrc(uint32_t insn,
                          TCGReg *r0, TCGReg *r1, TCGReg *r2, TCGCond *c3)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *r2 = extract32(insn, 16, 4);
    *c3 = extract32(insn, 20, 4);
}

static void tci_args_rrrbb(uint32_t insn, TCGReg *r0, TCGReg *r1,
                           TCGReg *r2, uint8_t *i3, uint8_t *i4)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *r2 = extract32(insn, 16, 4);
    *i3 = extract32(insn, 20, 6);
    *i4 = extract32(insn, 26, 6);
}

static void tci_args_rrrr(uint32_t insn,
                          TCGReg *r0, TCGReg *r1, TCGReg *r2, TCGReg *r3)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *r2 = extract32(insn, 16, 4);
    *r3 = extract32(insn, 20, 4);
}

static void tci_args_rrrrrc(uint32_t insn, TCGReg *r0, TCGReg *r1,
                            TCGReg *r2, TCGReg *r3, TCGReg *r4, TCGCond *c5)
{
    *r0 = extract32(insn, 8, 4);
    *r1 = extract32(insn, 12, 4);
    *r2 = extract32(insn, 16, 4);
    *r3 = extract32(insn, 20, 4);
    *r4 = extract32(insn, 24, 4);
    *c5 = extract32(insn, 28, 4);
}

static bool tci_compare32(uint32_t u0, uint32_t u1, TCGCond condition)
{
    bool result = false;
    int32_t i0 = u0;
    int32_t i1 = u1;
    switch (condition) {
    case TCG_COND_EQ:
        result = (u0 == u1);
        break;
    case TCG_COND_NE:
        result = (u0 != u1);
        break;
    case TCG_COND_LT:
        result = (i0 < i1);
        break;
    case TCG_COND_GE:
        result = (i0 >= i1);
        break;
    case TCG_COND_LE:
        result = (i0 <= i1);
        break;
    case TCG_COND_GT:
        result = (i0 > i1);
        break;
    case TCG_COND_LTU:
        result = (u0 < u1);
        break;
    case TCG_COND_GEU:
        result = (u0 >= u1);
        break;
    case TCG_COND_LEU:
        result = (u0 <= u1);
        break;
    case TCG_COND_GTU:
        result = (u0 > u1);
        break;
    case TCG_COND_TSTEQ:
        result = (u0 & u1) == 0;
        break;
    case TCG_COND_TSTNE:
        result = (u0 & u1) != 0;
        break;
    default:
        g_assert_not_reached();
    }
    return result;
}

static bool tci_compare64(uint64_t u0, uint64_t u1, TCGCond condition)
{
    bool result = false;
    int64_t i0 = u0;
    int64_t i1 = u1;
    switch (condition) {
    case TCG_COND_EQ:
        result = (u0 == u1);
        break;
    case TCG_COND_NE:
        result = (u0 != u1);
        break;
    case TCG_COND_LT:
        result = (i0 < i1);
        break;
    case TCG_COND_GE:
        result = (i0 >= i1);
        break;
    case TCG_COND_LE:
        result = (i0 <= i1);
        break;
    case TCG_COND_GT:
        result = (i0 > i1);
        break;
    case TCG_COND_LTU:
        result = (u0 < u1);
        break;
    case TCG_COND_GEU:
        result = (u0 >= u1);
        break;
    case TCG_COND_LEU:
        result = (u0 <= u1);
        break;
    case TCG_COND_GTU:
        result = (u0 > u1);
        break;
    case TCG_COND_TSTEQ:
        result = (u0 & u1) == 0;
        break;
    case TCG_COND_TSTNE:
        result = (u0 & u1) != 0;
        break;
    default:
        g_assert_not_reached();
    }
    return result;
}

static uint64_t tci_qemu_ld(CPUArchState *env, uint64_t taddr,
                            MemOpIdx oi, const void *tb_ptr)
{
    MemOp mop = get_memop(oi);
    uintptr_t ra = (uintptr_t)tb_ptr;

    switch (mop & MO_SSIZE) {
    case MO_UB:
        return helper_ldub_mmu(env, taddr, oi, ra);
    case MO_SB:
        return helper_ldsb_mmu(env, taddr, oi, ra);
    case MO_UW:
        return helper_lduw_mmu(env, taddr, oi, ra);
    case MO_SW:
        return helper_ldsw_mmu(env, taddr, oi, ra);
    case MO_UL:
        return helper_ldul_mmu(env, taddr, oi, ra);
    case MO_SL:
        return helper_ldsl_mmu(env, taddr, oi, ra);
    case MO_UQ:
        return helper_ldq_mmu(env, taddr, oi, ra);
    default:
        g_assert_not_reached();
    }
}

static void tci_qemu_st(CPUArchState *env, uint64_t taddr, uint64_t val,
                        MemOpIdx oi, const void *tb_ptr)
{
    MemOp mop = get_memop(oi);
    uintptr_t ra = (uintptr_t)tb_ptr;

    switch (mop & MO_SIZE) {
    case MO_UB:
        helper_stb_mmu(env, taddr, val, oi, ra);
        break;
    case MO_UW:
        helper_stw_mmu(env, taddr, val, oi, ra);
        break;
    case MO_UL:
        helper_stl_mmu(env, taddr, val, oi, ra);
        break;
    case MO_UQ:
        helper_stq_mmu(env, taddr, val, oi, ra);
        break;
    default:
        g_assert_not_reached();
    }
}

/* iOS arm64 direct calls for fixed signatures only. */
extern const void *helper_lookup_tb_ptr(CPUArchState *env);
#ifndef TFT_GENERIC_PIXEL_CALL
/* See ios-pixel-op.h, DEF_HELPER_3(tft_pixel_batch, void, env, i32, i32). */
extern void helper_tft_pixel_batch(CPUArchState *, uint32_t, uint32_t);
#endif

/* Interpret pseudo code in tb. */
/*
 * Disable CFI checks.
 * One possible operation in the pseudo code is a call to binary code.
 * Therefore, disable CFI checks in the interpreter function
 */
uintptr_t QEMU_DISABLE_CFI tcg_qemu_tb_exec(CPUArchState *env,
                                            const void *v_tb_ptr)
{
    const uint32_t *tb_ptr = v_tb_ptr;
    tcg_target_ulong regs[TCG_TARGET_NB_REGS];
    uint64_t stack[(TCG_STATIC_CALL_ARGS_SIZE + TCG_STATIC_FRAME_SIZE)
                   / sizeof(uint64_t)];
    bool carry = false;

    regs[TCG_AREG0] = (tcg_target_ulong)env;
    regs[TCG_REG_CALL_STACK] = (uintptr_t)stack;
    tci_assert(tb_ptr);

    for (;;) {
        uint32_t insn;
        TCGReg r0, r1, r2, r3, r4;
        tcg_target_ulong t1;
        TCGCond condition;
        uint8_t pos, len;
        uint32_t tmp32;
        uint64_t tmp64, taddr;
        MemOpIdx oi;
        int32_t ofs;
        void *ptr;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Winitializer-overrides"
        static void *const tft_labels[256] = {
            [0 ... 255] = &&tft_invalid,
            [INDEX_op_call] = &&tft_INDEX_op_call,
            [INDEX_op_br] = &&tft_INDEX_op_br,
#if TCG_TARGET_REG_BITS == 32
            [INDEX_op_setcond2_i32] = &&tft_INDEX_op_setcond2_i32,
#elif TCG_TARGET_REG_BITS == 64
            [INDEX_op_setcond] = &&tft_INDEX_op_setcond,
            [INDEX_op_movcond] = &&tft_INDEX_op_movcond,
#endif
            [INDEX_op_mov] = &&tft_INDEX_op_mov,
            [INDEX_op_tci_movi] = &&tft_INDEX_op_tci_movi,
            [INDEX_op_tci_movl] = &&tft_INDEX_op_tci_movl,
            [INDEX_op_tci_setcarry] = &&tft_INDEX_op_tci_setcarry,
            [INDEX_op_ld8u] = &&tft_INDEX_op_ld8u,
            [INDEX_op_ld8s] = &&tft_INDEX_op_ld8s,
            [INDEX_op_ld16u] = &&tft_INDEX_op_ld16u,
            [INDEX_op_ld16s] = &&tft_INDEX_op_ld16s,
            [INDEX_op_ld] = &&tft_INDEX_op_ld,
            [INDEX_op_st8] = &&tft_INDEX_op_st8,
            [INDEX_op_st16] = &&tft_INDEX_op_st16,
            [INDEX_op_st] = &&tft_INDEX_op_st,
            [INDEX_op_add] = &&tft_INDEX_op_add,
            [INDEX_op_sub] = &&tft_INDEX_op_sub,
            [INDEX_op_mul] = &&tft_INDEX_op_mul,
            [INDEX_op_and] = &&tft_INDEX_op_and,
            [INDEX_op_or] = &&tft_INDEX_op_or,
            [INDEX_op_xor] = &&tft_INDEX_op_xor,
            [INDEX_op_andc] = &&tft_INDEX_op_andc,
            [INDEX_op_orc] = &&tft_INDEX_op_orc,
            [INDEX_op_eqv] = &&tft_INDEX_op_eqv,
            [INDEX_op_nand] = &&tft_INDEX_op_nand,
            [INDEX_op_nor] = &&tft_INDEX_op_nor,
            [INDEX_op_neg] = &&tft_INDEX_op_neg,
            [INDEX_op_not] = &&tft_INDEX_op_not,
            [INDEX_op_ctpop] = &&tft_INDEX_op_ctpop,
            [INDEX_op_addco] = &&tft_INDEX_op_addco,
            [INDEX_op_addci] = &&tft_INDEX_op_addci,
            [INDEX_op_addcio] = &&tft_INDEX_op_addcio,
            [INDEX_op_subbo] = &&tft_INDEX_op_subbo,
            [INDEX_op_subbi] = &&tft_INDEX_op_subbi,
            [INDEX_op_subbio] = &&tft_INDEX_op_subbio,
            [INDEX_op_muls2] = &&tft_INDEX_op_muls2,
#if TCG_TARGET_REG_BITS == 32
#else
#endif
            [INDEX_op_mulu2] = &&tft_INDEX_op_mulu2,
#if TCG_TARGET_REG_BITS == 32
#else
#endif
            [INDEX_op_tci_divs32] = &&tft_INDEX_op_tci_divs32,
            [INDEX_op_tci_divu32] = &&tft_INDEX_op_tci_divu32,
            [INDEX_op_tci_rems32] = &&tft_INDEX_op_tci_rems32,
            [INDEX_op_tci_remu32] = &&tft_INDEX_op_tci_remu32,
            [INDEX_op_tci_clz32] = &&tft_INDEX_op_tci_clz32,
            [INDEX_op_tci_ctz32] = &&tft_INDEX_op_tci_ctz32,
            [INDEX_op_tci_setcond32] = &&tft_INDEX_op_tci_setcond32,
            [INDEX_op_tci_movcond32] = &&tft_INDEX_op_tci_movcond32,
            [INDEX_op_shl] = &&tft_INDEX_op_shl,
            [INDEX_op_shr] = &&tft_INDEX_op_shr,
            [INDEX_op_sar] = &&tft_INDEX_op_sar,
            [INDEX_op_tci_rotl32] = &&tft_INDEX_op_tci_rotl32,
            [INDEX_op_tci_rotr32] = &&tft_INDEX_op_tci_rotr32,
            [INDEX_op_deposit] = &&tft_INDEX_op_deposit,
            [INDEX_op_extract] = &&tft_INDEX_op_extract,
            [INDEX_op_sextract] = &&tft_INDEX_op_sextract,
            [INDEX_op_brcond] = &&tft_INDEX_op_brcond,
            [INDEX_op_bswap16] = &&tft_INDEX_op_bswap16,
            [INDEX_op_bswap32] = &&tft_INDEX_op_bswap32,
#if TCG_TARGET_REG_BITS == 64
            [INDEX_op_ld32u] = &&tft_INDEX_op_ld32u,
            [INDEX_op_ld32s] = &&tft_INDEX_op_ld32s,
            [INDEX_op_st32] = &&tft_INDEX_op_st32,
            [INDEX_op_divs] = &&tft_INDEX_op_divs,
            [INDEX_op_divu] = &&tft_INDEX_op_divu,
            [INDEX_op_rems] = &&tft_INDEX_op_rems,
            [INDEX_op_remu] = &&tft_INDEX_op_remu,
            [INDEX_op_clz] = &&tft_INDEX_op_clz,
            [INDEX_op_ctz] = &&tft_INDEX_op_ctz,
            [INDEX_op_rotl] = &&tft_INDEX_op_rotl,
            [INDEX_op_rotr] = &&tft_INDEX_op_rotr,
            [INDEX_op_ext_i32_i64] = &&tft_INDEX_op_ext_i32_i64,
            [INDEX_op_extu_i32_i64] = &&tft_INDEX_op_extu_i32_i64,
            [INDEX_op_bswap64] = &&tft_INDEX_op_bswap64,
#endif /* TCG_TARGET_REG_BITS == 64 */
            [INDEX_op_exit_tb] = &&tft_INDEX_op_exit_tb,
            [INDEX_op_goto_tb] = &&tft_INDEX_op_goto_tb,
            [INDEX_op_goto_ptr] = &&tft_INDEX_op_goto_ptr,
            [INDEX_op_qemu_ld] = &&tft_INDEX_op_qemu_ld,
            [INDEX_op_qemu_st] = &&tft_INDEX_op_qemu_st,
            [INDEX_op_qemu_ld2] = &&tft_INDEX_op_qemu_ld2,
            [INDEX_op_qemu_st2] = &&tft_INDEX_op_qemu_st2,
            [INDEX_op_mb] = &&tft_INDEX_op_mb,
        };
#pragma clang diagnostic pop
/* Keep dispatch sites independent for arm64 branch prediction.
 * The empty constraint changes no bits and emits no host instructions.
 * Each site has a different compile-time constant so Clang cannot
 * combine all handlers into a single shared indirect branch. */
#if defined(__clang__) && defined(__aarch64__) && !defined(TFT_SHARED_DISPATCH)
# define TFT_SITE(p) __asm__ volatile ("" : "+r" (p) : "i" (__COUNTER__))
#else
# define TFT_SITE(p) ((void)0)
#endif
#define TFT_NEXT() do {                         \
    insn = *tb_ptr++;                           \
    void *target = tft_labels[insn & 255u];     \
    TFT_SITE(target);                           \
    goto *target;                               \
} while (0)
        TFT_NEXT();
        tft_INDEX_op_call:
            {
                void *call_slots[MAX_CALL_IARGS];
                ffi_cif *cif;
                void *func;
                unsigned i, s, n;

                tci_args_nl(insn, tb_ptr, &len, &ptr);
                func = ((void **)ptr)[0];
                cif = ((void **)ptr)[1];

                if (func == (void *)helper_lookup_tb_ptr &&
                    sizeof(void *) == 8 && len == 2 && cif->nargs == 1 &&
                    cif->abi == FFI_DEFAULT_ABI &&
                    cif->rtype == &ffi_type_pointer &&
                    cif->arg_types[0] == &ffi_type_pointer) {
                    /* Match ffi_call's argument slot and result storage.
                     * Preserve the helper's original return-address context. */
                    CPUArchState *arg;
                    const void *result;
                    memcpy(&arg, &stack[0], sizeof(arg));
                    tci_tb_ptr = (uintptr_t)tb_ptr;
                    result = helper_lookup_tb_ptr(arg);
                    memcpy(&stack[0], &result, sizeof(result));
                    /* Fold only the exact lookup -> goto_ptr r0 sequence. */
                    if ((*tb_ptr & 0xfffu) ==
                        (INDEX_op_goto_ptr | (TCG_REG_R0 << 8))) {
                        if (result == NULL) {
                            return 0;
                        }
                        memcpy(&regs[TCG_REG_R0], &result, sizeof(result));
                        tb_ptr = result;
                        TFT_NEXT();
                    }
#ifndef TFT_GENERIC_PIXEL_CALL
                } else if (func == (void *)helper_tft_pixel_batch &&
                           sizeof(void *) == 8 && len == 0 && cif->nargs == 3 &&
                           cif->abi == FFI_DEFAULT_ABI &&
                           cif->rtype == &ffi_type_void &&
                           cif->arg_types[0] == &ffi_type_pointer &&
                           cif->arg_types[1] == &ffi_type_uint32 &&
                           cif->arg_types[2] == &ffi_type_uint32) {
                    CPUArchState *arg;
                    uint32_t op, mmu;
                    memcpy(&arg, &stack[0], sizeof(arg));
                    memcpy(&op, &stack[1], sizeof(op));
                    memcpy(&mmu, &stack[2], sizeof(mmu));
                    tci_tb_ptr = (uintptr_t)tb_ptr;
                    helper_tft_pixel_batch(arg, op, mmu);
#endif
                } else {
                    n = cif->nargs;
                    for (i = s = 0; i < n; ++i) {
                        ffi_type *t = cif->arg_types[i];
                        call_slots[i] = &stack[s];
                        s += DIV_ROUND_UP(t->size, 8);
                    }

                    /* Helpers may access the return address. */
                    tci_tb_ptr = (uintptr_t)tb_ptr;
                    ffi_call(cif, func, stack, call_slots);
                }
            }

            switch (len) {
            case 0: /* void */
                break;
            case 1: /* uint32_t */
                /*
                 * The result winds up "left-aligned" in the stack[0] slot.
                 * Note that libffi has an odd special case in that it will
                 * always widen an integral result to ffi_arg.
                 */
                if (sizeof(ffi_arg) == 8) {
                    regs[TCG_REG_R0] = (uint32_t)stack[0];
                } else {
                    regs[TCG_REG_R0] = *(uint32_t *)stack;
                }
                break;
            case 2: /* uint64_t */
                /*
                 * For TCG_TARGET_REG_BITS == 32, the register pair
                 * must stay in host memory order.
                 */
                memcpy(&regs[TCG_REG_R0], stack, 8);
                break;
            case 3: /* Int128 */
                memcpy(&regs[TCG_REG_R0], stack, 16);
                break;
            default:
                g_assert_not_reached();
            }
            TFT_NEXT();

        tft_INDEX_op_br:
            tci_args_l(insn, tb_ptr, &ptr);
            tb_ptr = ptr;
            TFT_NEXT();
#if TCG_TARGET_REG_BITS == 32
        tft_INDEX_op_setcond2_i32:
            tci_args_rrrrrc(insn, &r0, &r1, &r2, &r3, &r4, &condition);
            regs[r0] = tci_compare64(tci_uint64(regs[r2], regs[r1]),
                                     tci_uint64(regs[r4], regs[r3]),
                                     condition);
            TFT_NEXT();
#elif TCG_TARGET_REG_BITS == 64
        tft_INDEX_op_setcond:
            tci_args_rrrc(insn, &r0, &r1, &r2, &condition);
            tmp32 = tci_compare64(regs[r1], regs[r2], condition);
            regs[r0] = tmp32;
            /* tgen_brcond emits setcond and brcond consecutively.
             * Keep the register result even when folding the branch. */
            if ((*tb_ptr & 0xfffu) == (INDEX_op_brcond | (r0 << 8))) {
                insn = *tb_ptr++;
                if (tmp32) {
                    tci_args_rl(insn, tb_ptr, &r0, &ptr);
                    tb_ptr = ptr;
                }
            }
            TFT_NEXT();
        tft_INDEX_op_movcond:
            tci_args_rrrrrc(insn, &r0, &r1, &r2, &r3, &r4, &condition);
            tmp32 = tci_compare64(regs[r1], regs[r2], condition);
            regs[r0] = regs[tmp32 ? r3 : r4];
            TFT_NEXT();
#endif
        tft_INDEX_op_mov:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = regs[r1];
            TFT_NEXT();
        tft_INDEX_op_tci_movi:
            tci_args_ri(insn, &r0, &t1);
            regs[r0] = t1;
            TFT_NEXT();
        tft_INDEX_op_tci_movl:
            tci_args_rl(insn, tb_ptr, &r0, &ptr);
            regs[r0] = *(tcg_target_ulong *)ptr;
            TFT_NEXT();
        tft_INDEX_op_tci_setcarry:
            carry = true;
            TFT_NEXT();

            /* Load/store operations (32 bit). */

        tft_INDEX_op_ld8u:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(uint8_t *)ptr;
            TFT_NEXT();
        tft_INDEX_op_ld8s:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(int8_t *)ptr;
            TFT_NEXT();
        tft_INDEX_op_ld16u:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(uint16_t *)ptr;
            TFT_NEXT();
        tft_INDEX_op_ld16s:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(int16_t *)ptr;
            TFT_NEXT();
        tft_INDEX_op_ld:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(tcg_target_ulong *)ptr;
            TFT_NEXT();
        tft_INDEX_op_st8:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            *(uint8_t *)ptr = regs[r0];
            TFT_NEXT();
        tft_INDEX_op_st16:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            *(uint16_t *)ptr = regs[r0];
            TFT_NEXT();
        tft_INDEX_op_st:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            *(tcg_target_ulong *)ptr = regs[r0];
            TFT_NEXT();

            /* Arithmetic operations (mixed 32/64 bit). */

        tft_INDEX_op_add:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] + regs[r2];
            TFT_NEXT();
        tft_INDEX_op_sub:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] - regs[r2];
            TFT_NEXT();
        tft_INDEX_op_mul:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] * regs[r2];
            TFT_NEXT();
        tft_INDEX_op_and:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] & regs[r2];
            TFT_NEXT();
        tft_INDEX_op_or:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] | regs[r2];
            TFT_NEXT();
        tft_INDEX_op_xor:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] ^ regs[r2];
            TFT_NEXT();
        tft_INDEX_op_andc:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] & ~regs[r2];
            TFT_NEXT();
        tft_INDEX_op_orc:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] | ~regs[r2];
            TFT_NEXT();
        tft_INDEX_op_eqv:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = ~(regs[r1] ^ regs[r2]);
            TFT_NEXT();
        tft_INDEX_op_nand:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = ~(regs[r1] & regs[r2]);
            TFT_NEXT();
        tft_INDEX_op_nor:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = ~(regs[r1] | regs[r2]);
            TFT_NEXT();
        tft_INDEX_op_neg:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = -regs[r1];
            TFT_NEXT();
        tft_INDEX_op_not:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = ~regs[r1];
            TFT_NEXT();
        tft_INDEX_op_ctpop:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = ctpop_tr(regs[r1]);
            TFT_NEXT();
        tft_INDEX_op_addco:
            tci_args_rrr(insn, &r0, &r1, &r2);
            t1 = regs[r1] + regs[r2];
            carry = t1 < regs[r1];
            regs[r0] = t1;
            TFT_NEXT();
        tft_INDEX_op_addci:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] + regs[r2] + carry;
            TFT_NEXT();
        tft_INDEX_op_addcio:
            tci_args_rrr(insn, &r0, &r1, &r2);
            if (carry) {
                t1 = regs[r1] + regs[r2] + 1;
                carry = t1 <= regs[r1];
            } else {
                t1 = regs[r1] + regs[r2];
                carry = t1 < regs[r1];
            }
            regs[r0] = t1;
            TFT_NEXT();
        tft_INDEX_op_subbo:
            tci_args_rrr(insn, &r0, &r1, &r2);
            carry = regs[r1] < regs[r2];
            regs[r0] = regs[r1] - regs[r2];
            TFT_NEXT();
        tft_INDEX_op_subbi:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] - regs[r2] - carry;
            TFT_NEXT();
        tft_INDEX_op_subbio:
            tci_args_rrr(insn, &r0, &r1, &r2);
            if (carry) {
                carry = regs[r1] <= regs[r2];
                regs[r0] = regs[r1] - regs[r2] - 1;
            } else {
                carry = regs[r1] < regs[r2];
                regs[r0] = regs[r1] - regs[r2];
            }
            TFT_NEXT();
        tft_INDEX_op_muls2:
            tci_args_rrrr(insn, &r0, &r1, &r2, &r3);
#if TCG_TARGET_REG_BITS == 32
            tmp64 = (int64_t)(int32_t)regs[r2] * (int32_t)regs[r3];
            tci_write_reg64(regs, r1, r0, tmp64);
#else
            muls64(&regs[r0], &regs[r1], regs[r2], regs[r3]);
#endif
            TFT_NEXT();
        tft_INDEX_op_mulu2:
            tci_args_rrrr(insn, &r0, &r1, &r2, &r3);
#if TCG_TARGET_REG_BITS == 32
            tmp64 = (uint64_t)(uint32_t)regs[r2] * (uint32_t)regs[r3];
            tci_write_reg64(regs, r1, r0, tmp64);
#else
            mulu64(&regs[r0], &regs[r1], regs[r2], regs[r3]);
#endif
            TFT_NEXT();

            /* Arithmetic operations (32 bit). */

        tft_INDEX_op_tci_divs32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (int32_t)regs[r1] / (int32_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_tci_divu32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (uint32_t)regs[r1] / (uint32_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_tci_rems32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (int32_t)regs[r1] % (int32_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_tci_remu32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (uint32_t)regs[r1] % (uint32_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_tci_clz32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            tmp32 = regs[r1];
            regs[r0] = tmp32 ? clz32(tmp32) : regs[r2];
            TFT_NEXT();
        tft_INDEX_op_tci_ctz32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            tmp32 = regs[r1];
            regs[r0] = tmp32 ? ctz32(tmp32) : regs[r2];
            TFT_NEXT();
        tft_INDEX_op_tci_setcond32:
            tci_args_rrrc(insn, &r0, &r1, &r2, &condition);
            tmp32 = tci_compare32(regs[r1], regs[r2], condition);
            regs[r0] = tmp32;
            /* tgen_brcond emits setcond and brcond consecutively.
             * Keep the register result even when folding the branch. */
            if ((*tb_ptr & 0xfffu) == (INDEX_op_brcond | (r0 << 8))) {
                insn = *tb_ptr++;
                if (tmp32) {
                    tci_args_rl(insn, tb_ptr, &r0, &ptr);
                    tb_ptr = ptr;
                }
            }
            TFT_NEXT();
        tft_INDEX_op_tci_movcond32:
            tci_args_rrrrrc(insn, &r0, &r1, &r2, &r3, &r4, &condition);
            tmp32 = tci_compare32(regs[r1], regs[r2], condition);
            regs[r0] = regs[tmp32 ? r3 : r4];
            TFT_NEXT();

            /* Shift/rotate operations. */

        tft_INDEX_op_shl:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] << (regs[r2] % TCG_TARGET_REG_BITS);
            TFT_NEXT();
        tft_INDEX_op_shr:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] >> (regs[r2] % TCG_TARGET_REG_BITS);
            TFT_NEXT();
        tft_INDEX_op_sar:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = ((tcg_target_long)regs[r1]
                        >> (regs[r2] % TCG_TARGET_REG_BITS));
            TFT_NEXT();
        tft_INDEX_op_tci_rotl32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = rol32(regs[r1], regs[r2] & 31);
            TFT_NEXT();
        tft_INDEX_op_tci_rotr32:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = ror32(regs[r1], regs[r2] & 31);
            TFT_NEXT();
        tft_INDEX_op_deposit:
            tci_args_rrrbb(insn, &r0, &r1, &r2, &pos, &len);
            regs[r0] = deposit_tr(regs[r1], pos, len, regs[r2]);
            TFT_NEXT();
        tft_INDEX_op_extract:
            tci_args_rrbb(insn, &r0, &r1, &pos, &len);
            regs[r0] = extract_tr(regs[r1], pos, len);
            TFT_NEXT();
        tft_INDEX_op_sextract:
            tci_args_rrbb(insn, &r0, &r1, &pos, &len);
            regs[r0] = sextract_tr(regs[r1], pos, len);
            TFT_NEXT();
        tft_INDEX_op_brcond:
            tci_args_rl(insn, tb_ptr, &r0, &ptr);
            if (regs[r0]) {
                tb_ptr = ptr;
            }
            TFT_NEXT();
        tft_INDEX_op_bswap16:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = bswap16(regs[r1]);
            TFT_NEXT();
        tft_INDEX_op_bswap32:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = bswap32(regs[r1]);
            TFT_NEXT();
#if TCG_TARGET_REG_BITS == 64
            /* Load/store operations (64 bit). */

        tft_INDEX_op_ld32u:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(uint32_t *)ptr;
            TFT_NEXT();
        tft_INDEX_op_ld32s:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            regs[r0] = *(int32_t *)ptr;
            TFT_NEXT();
        tft_INDEX_op_st32:
            tci_args_rrs(insn, &r0, &r1, &ofs);
            ptr = (void *)(regs[r1] + ofs);
            *(uint32_t *)ptr = regs[r0];
            TFT_NEXT();

            /* Arithmetic operations (64 bit). */

        tft_INDEX_op_divs:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (int64_t)regs[r1] / (int64_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_divu:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (uint64_t)regs[r1] / (uint64_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_rems:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (int64_t)regs[r1] % (int64_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_remu:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = (uint64_t)regs[r1] % (uint64_t)regs[r2];
            TFT_NEXT();
        tft_INDEX_op_clz:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] ? clz64(regs[r1]) : regs[r2];
            TFT_NEXT();
        tft_INDEX_op_ctz:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = regs[r1] ? ctz64(regs[r1]) : regs[r2];
            TFT_NEXT();

            /* Shift/rotate operations (64 bit). */

        tft_INDEX_op_rotl:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = rol64(regs[r1], regs[r2] & 63);
            TFT_NEXT();
        tft_INDEX_op_rotr:
            tci_args_rrr(insn, &r0, &r1, &r2);
            regs[r0] = ror64(regs[r1], regs[r2] & 63);
            TFT_NEXT();
        tft_INDEX_op_ext_i32_i64:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = (int32_t)regs[r1];
            TFT_NEXT();
        tft_INDEX_op_extu_i32_i64:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = (uint32_t)regs[r1];
            TFT_NEXT();
        tft_INDEX_op_bswap64:
            tci_args_rr(insn, &r0, &r1);
            regs[r0] = bswap64(regs[r1]);
            TFT_NEXT();
#endif /* TCG_TARGET_REG_BITS == 64 */

            /* QEMU specific operations. */

        tft_INDEX_op_exit_tb:
            tci_args_l(insn, tb_ptr, &ptr);
            return (uintptr_t)ptr;

        tft_INDEX_op_goto_tb:
            tci_args_l(insn, tb_ptr, &ptr);
            tb_ptr = *(void **)ptr;
            TFT_NEXT();

        tft_INDEX_op_goto_ptr:
            tci_args_r(insn, &r0);
            ptr = (void *)regs[r0];
            if (!ptr) {
                return 0;
            }
            tb_ptr = ptr;
            TFT_NEXT();

        tft_INDEX_op_qemu_ld:
            tci_args_rrm(insn, &r0, &r1, &oi);
            taddr = regs[r1];
            regs[r0] = tci_qemu_ld(env, taddr, oi, tb_ptr);
            TFT_NEXT();

        tft_INDEX_op_qemu_st:
            tci_args_rrm(insn, &r0, &r1, &oi);
            taddr = regs[r1];
            tci_qemu_st(env, taddr, regs[r0], oi, tb_ptr);
            TFT_NEXT();

        tft_INDEX_op_qemu_ld2:
            tcg_debug_assert(TCG_TARGET_REG_BITS == 32);
            tci_args_rrrr(insn, &r0, &r1, &r2, &r3);
            taddr = regs[r2];
            oi = regs[r3];
            tmp64 = tci_qemu_ld(env, taddr, oi, tb_ptr);
            tci_write_reg64(regs, r1, r0, tmp64);
            TFT_NEXT();

        tft_INDEX_op_qemu_st2:
            tcg_debug_assert(TCG_TARGET_REG_BITS == 32);
            tci_args_rrrr(insn, &r0, &r1, &r2, &r3);
            tmp64 = tci_uint64(regs[r1], regs[r0]);
            taddr = regs[r2];
            oi = regs[r3];
            tci_qemu_st(env, taddr, tmp64, oi, tb_ptr);
            TFT_NEXT();

        tft_INDEX_op_mb:
            /* Ensure ordering for all kinds */
            smp_mb();
            TFT_NEXT();
        tft_invalid:
            g_assert_not_reached();
#undef TFT_SITE
#undef TFT_NEXT
    }
}

/*
 * Disassembler that matches the interpreter
 */

static const char *str_r(TCGReg r)
{
    static const char regs[TCG_TARGET_NB_REGS][4] = {
        "r0", "r1", "r2",  "r3",  "r4",  "r5",  "r6",  "r7",
        "r8", "r9", "r10", "r11", "r12", "r13", "env", "sp"
    };

    QEMU_BUILD_BUG_ON(TCG_AREG0 != TCG_REG_R14);
    QEMU_BUILD_BUG_ON(TCG_REG_CALL_STACK != TCG_REG_R15);

    assert((unsigned)r < TCG_TARGET_NB_REGS);
    return regs[r];
}

static const char *str_c(TCGCond c)
{
    static const char cond[16][8] = {
        [TCG_COND_NEVER] = "never",
        [TCG_COND_ALWAYS] = "always",
        [TCG_COND_EQ] = "eq",
        [TCG_COND_NE] = "ne",
        [TCG_COND_LT] = "lt",
        [TCG_COND_GE] = "ge",
        [TCG_COND_LE] = "le",
        [TCG_COND_GT] = "gt",
        [TCG_COND_LTU] = "ltu",
        [TCG_COND_GEU] = "geu",
        [TCG_COND_LEU] = "leu",
        [TCG_COND_GTU] = "gtu",
        [TCG_COND_TSTEQ] = "tsteq",
        [TCG_COND_TSTNE] = "tstne",
    };

    assert((unsigned)c < ARRAY_SIZE(cond));
    assert(cond[c][0] != 0);
    return cond[c];
}

/* Disassemble TCI bytecode. */
int print_insn_tci(bfd_vma addr, disassemble_info *info)
{
    const uint32_t *tb_ptr = (const void *)(uintptr_t)addr;
    const TCGOpDef *def;
    const char *op_name;
    uint32_t insn;
    TCGOpcode op;
    TCGReg r0, r1, r2, r3, r4;
    tcg_target_ulong i1;
    int32_t s2;
    TCGCond c;
    MemOpIdx oi;
    uint8_t pos, len;
    void *ptr;

    /* TCI is always the host, so we don't need to load indirect. */
    insn = *tb_ptr++;

    info->fprintf_func(info->stream, "%08x  ", insn);

    op = extract32(insn, 0, 8);
    def = &tcg_op_defs[op];
    op_name = def->name;

    switch (op) {
    case INDEX_op_br:
    case INDEX_op_exit_tb:
    case INDEX_op_goto_tb:
        tci_args_l(insn, tb_ptr, &ptr);
        info->fprintf_func(info->stream, "%-12s  %p", op_name, ptr);
        break;

    case INDEX_op_goto_ptr:
        tci_args_r(insn, &r0);
        info->fprintf_func(info->stream, "%-12s  %s", op_name, str_r(r0));
        break;

    case INDEX_op_call:
        tci_args_nl(insn, tb_ptr, &len, &ptr);
        info->fprintf_func(info->stream, "%-12s  %d, %p", op_name, len, ptr);
        break;

    case INDEX_op_brcond:
        tci_args_rl(insn, tb_ptr, &r0, &ptr);
        info->fprintf_func(info->stream, "%-12s  %s, 0, ne, %p",
                           op_name, str_r(r0), ptr);
        break;

    case INDEX_op_setcond:
    case INDEX_op_tci_setcond32:
        tci_args_rrrc(insn, &r0, &r1, &r2, &c);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %s, %s",
                           op_name, str_r(r0), str_r(r1), str_r(r2), str_c(c));
        break;

    case INDEX_op_tci_movi:
        tci_args_ri(insn, &r0, &i1);
        info->fprintf_func(info->stream, "%-12s  %s, 0x%" TCG_PRIlx,
                           op_name, str_r(r0), i1);
        break;

    case INDEX_op_tci_movl:
        tci_args_rl(insn, tb_ptr, &r0, &ptr);
        info->fprintf_func(info->stream, "%-12s  %s, %p",
                           op_name, str_r(r0), ptr);
        break;

    case INDEX_op_tci_setcarry:
        info->fprintf_func(info->stream, "%-12s", op_name);
        break;

    case INDEX_op_ld8u:
    case INDEX_op_ld8s:
    case INDEX_op_ld16u:
    case INDEX_op_ld16s:
    case INDEX_op_ld32u:
    case INDEX_op_ld:
    case INDEX_op_st8:
    case INDEX_op_st16:
    case INDEX_op_st32:
    case INDEX_op_st:
        tci_args_rrs(insn, &r0, &r1, &s2);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %d",
                           op_name, str_r(r0), str_r(r1), s2);
        break;

    case INDEX_op_bswap16:
    case INDEX_op_bswap32:
    case INDEX_op_ctpop:
    case INDEX_op_mov:
    case INDEX_op_neg:
    case INDEX_op_not:
    case INDEX_op_ext_i32_i64:
    case INDEX_op_extu_i32_i64:
    case INDEX_op_bswap64:
        tci_args_rr(insn, &r0, &r1);
        info->fprintf_func(info->stream, "%-12s  %s, %s",
                           op_name, str_r(r0), str_r(r1));
        break;

    case INDEX_op_add:
    case INDEX_op_addci:
    case INDEX_op_addcio:
    case INDEX_op_addco:
    case INDEX_op_and:
    case INDEX_op_andc:
    case INDEX_op_clz:
    case INDEX_op_ctz:
    case INDEX_op_divs:
    case INDEX_op_divu:
    case INDEX_op_eqv:
    case INDEX_op_mul:
    case INDEX_op_nand:
    case INDEX_op_nor:
    case INDEX_op_or:
    case INDEX_op_orc:
    case INDEX_op_rems:
    case INDEX_op_remu:
    case INDEX_op_rotl:
    case INDEX_op_rotr:
    case INDEX_op_sar:
    case INDEX_op_shl:
    case INDEX_op_shr:
    case INDEX_op_sub:
    case INDEX_op_subbi:
    case INDEX_op_subbio:
    case INDEX_op_subbo:
    case INDEX_op_xor:
    case INDEX_op_tci_ctz32:
    case INDEX_op_tci_clz32:
    case INDEX_op_tci_divs32:
    case INDEX_op_tci_divu32:
    case INDEX_op_tci_rems32:
    case INDEX_op_tci_remu32:
    case INDEX_op_tci_rotl32:
    case INDEX_op_tci_rotr32:
        tci_args_rrr(insn, &r0, &r1, &r2);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %s",
                           op_name, str_r(r0), str_r(r1), str_r(r2));
        break;

    case INDEX_op_deposit:
        tci_args_rrrbb(insn, &r0, &r1, &r2, &pos, &len);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %s, %d, %d",
                           op_name, str_r(r0), str_r(r1), str_r(r2), pos, len);
        break;

    case INDEX_op_extract:
    case INDEX_op_sextract:
        tci_args_rrbb(insn, &r0, &r1, &pos, &len);
        info->fprintf_func(info->stream, "%-12s  %s,%s,%d,%d",
                           op_name, str_r(r0), str_r(r1), pos, len);
        break;

    case INDEX_op_tci_movcond32:
    case INDEX_op_movcond:
    case INDEX_op_setcond2_i32:
        tci_args_rrrrrc(insn, &r0, &r1, &r2, &r3, &r4, &c);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %s, %s, %s, %s",
                           op_name, str_r(r0), str_r(r1), str_r(r2),
                           str_r(r3), str_r(r4), str_c(c));
        break;

    case INDEX_op_muls2:
    case INDEX_op_mulu2:
        tci_args_rrrr(insn, &r0, &r1, &r2, &r3);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %s, %s",
                           op_name, str_r(r0), str_r(r1),
                           str_r(r2), str_r(r3));
        break;

    case INDEX_op_qemu_ld:
    case INDEX_op_qemu_st:
        tci_args_rrm(insn, &r0, &r1, &oi);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %x",
                           op_name, str_r(r0), str_r(r1), oi);
        break;

    case INDEX_op_qemu_ld2:
    case INDEX_op_qemu_st2:
        tci_args_rrrr(insn, &r0, &r1, &r2, &r3);
        info->fprintf_func(info->stream, "%-12s  %s, %s, %s, %s",
                           op_name, str_r(r0), str_r(r1),
                           str_r(r2), str_r(r3));
        break;

    case 0:
        /* tcg_out_nop_fill uses zeros */
        if (insn == 0) {
            info->fprintf_func(info->stream, "align");
            break;
        }
        /* fall through */

    default:
        info->fprintf_func(info->stream, "illegal opcode %d", op);
        break;
    }

    return sizeof(insn);
}
