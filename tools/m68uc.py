#!/usr/bin/env python3
"""mach68 -- the 68000's microprogram and its assembler.

    python3 tools/m68uc.py            writes rtl/cpu/m68/m68_ucode.vh

The gateware 68000 (rtl/cpu/m68/m68.v) is a datapath steered by one wide
microword per system clock. This file is the microprogram: one W() per
microword, in the order and with the clocks of model/m68.c's routines.
The assembler places the words (tables at aligned addresses, for
dispatch), checks them, and writes m68_ucode.vh: the field slices of the
microword register `uir`, a localparam for every field value and entry
point, and the control store's contents.

A word is a label and a string of fields:
    key=value   a field (values are the names in FIELDS)
    go=L        next word (na); with ds=..., the table L, indexed
    br=C:L      if condition C, next is L (nb) instead
    rt=L        return address pushed by call (always) or callb (if C)
    flags       wt (wait for read data), call, callb, ret, bonly (no post
                when C), endi (instruction ends), and the one-bit fields
A word that posts a bus event waits until the queue has room (hardware).
docs/m68.md says how the datapath reads each field.
"""
import os, sys

FIELDS = [
    # bus event
    ('post', 'NONE EXT PF RD16 RD8 RDSZ WR16 WR8 WRSZ IDLE IACK'),
    ('pa',   'AU TEA TEAP2 TEAM2 TX AV ADD VEC0 VEC2 IACK'),
    ('fc',   'P D E SP SD'),
    ('rd',   'NONE IRC NIRC VEC TVW TVH TVL TVB TDW TDH TDL TDB TDSB TXH TXL RDSZV'),
    ('wdat', 'TRL TRH TRB TXL TXH TPCL TPCH OLDSR IRS AEAL AEAH TDL SRW MPB PSL PSSZ TVSZ'),
    ('ns',   'K CNT L2 L4 IMML BITR ARL ADDA LEA SCC BCC XR SHIFT MUL DIV0 DIVR'),
    # address adder
    ('aa',   'ZERO TEA TX AU AUM2 PCF TPC ANR AND ANE DNE DNR DND SP'),
    ('ab',   'Z P2 P4 P6 M1 M2 M4 M6 M8 M10 M12 M14 STE MSTE STR MSTR STD MSTD X16 XIX X8 TV RTSN CMPS P24SZ MSZ'),
    # register file write
    ('rw',   'NONE DNR DND ANR AND ANE SP IDX'),
    ('rs',   'ADD AV TV TX TR TEA OSP ALU MRGTR MRGTVW MRGSR MMV MOVEP SH DIV'),
    ('rwc',  'AL NAE OAE NLA NCMPI FM3 L CMPM NDIVF'),
    # temporaries
    ('tea',  'NONE ADD AV HIIRC LOIRC TXIRC'),
    ('tx',   'NONE ADD AV TPC TEA TD PS IRCB HIIRC TVIRC AU AUM2'),
    ('tv',   'NONE AV IMM LOIRC HIIRC IRCW SX16IRC Q ADDW'),
    ('td',   'NONE ZERO STAT ADD DNR'),
    ('tr',   'NONE ALU TV SRW MUL SHM CCFF PS'),
    ('au',   'NONE PAP2'),
    ('pcf',  'NONE AU AUM2 P2 P4 P2NL P24 TPC TD PAP2'),
    ('tpc',  'NONE AU AUM2 PCF ADD IRQ'),
    # status register and the ALU
    ('sr',   'NONE SETS IRQ ISR MT RTX IRC'),
    ('cc',   'NONE ALU ALUG MVBLK MVAI CHK DIVZ DIVOV DIVF SHR SHM'),
    ('alu',  'PASS ADD SUB CMP ADDX SUBX AND OR EOR NOT NEG NEGX CLR ABCD SBCD SWAP EXTW EXTL TAS BTST FBIT FIMM FUN FLINE FX FQ FA'),
    ('as',   'TV DNR DND AND X8 Q SXTVZ TR TD LOW R15L'),
    ('ad',   'TD ZERO DNR DND ANR AND IRCW'),
    ('az',   'ESZ FSZ BYTE WORD LONG'),
    # instruction state
    ('ea',   'NONE SRC DST'),
    ('sz',   'NONE FSZ MOVE BYTE WORD LONG MM DMODE'),
    ('efc',  'NONE FCD FCOFS FCOFE'),
    ('cnt',  'NONE K DEC IPL MOVEP SHC MULPOP'),
    ('vec',  'NONE K TRAP AEV'),
    ('list', 'NONE IRC CLRIDX CLRLOW'),
    ('idx',  'NONE LOW NEXT'),
    ('g0',   'NONE SET CLR'),
    ('unit', 'NONE DIVGO SHGO'),
    # sequencing
    ('cs',   'NONE SZL SZFL CC V LISTZ LNEXTZ CNT1 OP7 FM0 SRCREG ABS CMPI FSZ0 DIVZ DIVOV DIVDONE SHDONE DNRW0'),
    ('ds',   'NONE ESZ EAKS EAKD EAKE CHK'),
]
FLAGS = 'wt endi dec hlt call callb ret bonly oldsr irs osp trc stp stc ir irc rsto ccnae'.split()
NUMS = {'n': 8, 'k': 8, 'kv': 8}
FAST = ('as', 'ad', 'az', 'alu')      # also kept in flip-flops: they steer the ALU (timing)
TABLES = {'EAI': 16, 'EAN': 16, 'EAR': 16, 'RDV': 4, 'RDD': 4, 'WR': 4, 'WRX': 4,
          'MMRT': 4, 'MMPDT': 4, 'MMWT': 4, 'CHKT': 4}

WORDS = []          # (label, dict)
def W(label, spec=''):
    d = {}
    for t in spec.split():
        if '=' in t:
            k, v = t.split('=', 1)
            if k == 'go': d['na'] = v
            elif k == 'br': c, l = v.split(':'); d['cs'] = c; d['nb'] = l
            else: d[k] = v
        else:
            d[t] = 1
    WORDS.append((label, d))

PFE = 'post=PF wt endi go=DEC'          # the last prefetch, and the instruction ends

# ===================================================================== reset, between instructions
W('RST',  'post=IDLE n=16 go=RST1')
W('RST1', 'post=RD16 pa=ADD aa=ZERO ab=Z fc=SP rd=TXH go=RST2')
W('RST2', 'post=RD16 pa=ADD aa=ZERO ab=P2 fc=SP rd=TXL go=RST3')
W('RST3', 'wt rw=SP rs=TX post=RD16 pa=ADD aa=ZERO ab=P4 fc=SP rd=TXH go=RST4')
W('RST4', 'post=RD16 pa=ADD aa=ZERO ab=P6 fc=SP rd=TXL go=RST5')
W('RST5', 'wt call go=RF rt=DEC')
W('DEC',  'dec')
W('HALT', 'hlt')
W('END',  'endi go=DEC')
W('PFEND', PFE)
W('PF',   'post=PF wt ret')

# ===================================================================== the effective address
# EA kinds: 0 Dn, 1 An, 2 (An), 3 (An)+, 4 -(An), 5 (d16,An), 6 (d8,An,Xn), 7 xxx.W, 8 xxx.L,
# 9 (d16,PC), 10 (d8,PC,Xn), 11 #imm.  em, er, esz say which; TEA gets the address.
def ea_words(tbl, pre, end, first_extra=''):
    """the EA routine: table words tbl.2 .. tbl.10, ending with `end` (ret, or a go)"""
    x = first_extra
    W(tbl + '.0', 'hlt'); W(tbl + '.1', 'hlt'); W(tbl + '.11', 'hlt')
    W(tbl + '.2', f'{x} tea=AV aa=ANE {end}')
    W(tbl + '.3', f'{x} tea=AV aa=ANE ab=STE rw=ANE rs=ADD rwc=NLA {end}')
    W(tbl + '.4', f'{x} {"post=IDLE n=2" if pre else ""} pcf=P2NL aa=ANE ab=MSTE rw=ANE rs=ADD tea=ADD {end}')
    W(tbl + '.5', f'{x} wt tea=ADD aa=ANE ab=X16 post=EXT {end}')
    W(tbl + '.6', f'{x} post=IDLE n=2 go={tbl}6B')
    W(tbl + '6B', f'wt tea=ADD aa=ANE ab=XIX post=EXT {end}')
    W(tbl + '.7', f'{x} wt pcf=P2 tea=ADD aa=ZERO ab=X16 post=EXT {end}')
    W(tbl + '.8', f'{x} wt pcf=P4 tea=HIIRC post=EXT go={tbl}8B')
    W(tbl + '8B', f'wt tea=LOIRC post=EXT {end}')
    W(tbl + '.9', f'{x} wt tea=ADD aa=AUM2 ab=X16 post=EXT {end}')
    W(tbl + '.10', f'{x} tea=ADD aa=AUM2 ab=Z post=IDLE n=2 go={tbl}10B')
    W(tbl + '10B', f'wt tea=ADD aa=TEA ab=XIX post=EXT {end}')
ea_words('EAI', True, 'ret')                     # with the predecrement's idle clocks
ea_words('EAN', False, 'ret')                    # without (LEA, PEA, MOVEM, MOVE's destination)
# EAR: an operand of any mode into TV (the source operand read)
W('EAR.0', 'tv=AV aa=DNE ret')
W('EAR.1', 'tv=AV aa=ANE ret')
W('EAR.11', 'wt tv=IMM pcf=P24 post=EXT br=SZL:EARIL ret')
W('EARIL', 'wt tv=LOIRC post=EXT ret')
for k, spec in [(2, 'tea=AV aa=ANE'), (3, 'tea=AV aa=ANE ab=STE rw=ANE rs=ADD rwc=NLA'),
                (4, 'post=IDLE n=2 pcf=P2NL aa=ANE ab=MSTE rw=ANE rs=ADD tea=ADD'),
                (5, 'wt tea=ADD aa=ANE ab=X16 post=EXT'), (7, 'wt pcf=P2 tea=ADD aa=ZERO ab=X16 post=EXT'),
                (9, 'wt tea=ADD aa=AUM2 ab=X16 post=EXT')]:
    W(f'EAR.{k}', f'efc=FCOFE {spec} ds=ESZ go=RDV')
W('EAR.6', 'efc=FCOFE post=IDLE n=2 go=EAR6B')
W('EAR6B', 'wt tea=ADD aa=ANE ab=XIX post=EXT ds=ESZ go=RDV')
W('EAR.8', 'efc=FCOFE wt pcf=P4 tea=HIIRC post=EXT go=EAR8B')
W('EAR8B', 'wt tea=LOIRC post=EXT ds=ESZ go=RDV')
W('EAR.10', 'efc=FCOFE tea=ADD aa=AUM2 ab=Z post=IDLE n=2 go=EAR10B')
W('EAR10B', 'wt tea=ADD aa=TEA ab=XIX post=EXT ds=ESZ go=RDV')

# ===================================================================== reads, writes, the pipeline
for t, d in (('RDV', 'TV'), ('RDD', 'TD')):
    W(f'{t}.0', f'post=RD8 pa=TEA fc=E rd={d}B ret')
    W(f'{t}.1', f'post=RD16 pa=TEA fc=E rd={d}W ret')
    W(f'{t}.2', f'post=RD16 pa=TEA fc=E rd={d}H go={t}L2')
    W(f'{t}L2', f'post=RD16 pa=TEAP2 fc=E rd={d}L ret')
W('WR.0', 'post=WR8 pa=TEA fc=D wdat=TRB ret')
W('WR.1', 'post=WR16 pa=TEA fc=D wdat=TRL ret')
W('WR.2', 'post=WR16 pa=TEA fc=D wdat=TRH go=WR2')
W('WR2',  'post=WR16 pa=TEAP2 fc=D wdat=TRL ret')
W('WRX.0', 'post=WR8 pa=TEA fc=D wdat=TRB ret')
W('WRX.1', 'post=WR16 pa=TEA fc=D wdat=TRL ret')
W('WRX.2', 'post=WR16 pa=TEAP2 fc=D wdat=TRL go=WRLO2')          # long: low word first
W('WRLO2', 'post=WR16 pa=TEA fc=D wdat=TRH ret')
W('RF',   'post=RD16 pa=TX fc=P rd=IRC au=PAP2 go=RF2')          # the pipeline from TX
W('RF2',  'post=PF wt pcf=AUM2 ret')
W('RF1',  'post=RD16 pa=TX fc=P rd=IRC au=PAP2 ret')
W('PUSH', 'aa=SP ab=M4 rw=SP rs=ADD post=WR16 pa=ADD fc=D wdat=TXH go=PUSH2')
W('PUSH2', 'aa=SP ab=P2 post=WR16 pa=ADD fc=D wdat=TXL ret')

# ===================================================================== exceptions
# group 1 and 2: VEC, TPC (the PC to stack), CNT (idle clocks first), OLDSR
W('X0', 'sr=SETS go=X1')
W('X1', 'post=IDLE ns=CNT tea=AV aa=SP go=X2')
W('X2', 'post=WR16 pa=ADD aa=TEA ab=M2 fc=SD wdat=TPCL go=X3')
W('X3', 'post=WR16 pa=ADD aa=TEA ab=M6 fc=SD wdat=OLDSR go=X4')
W('X4', 'post=WR16 pa=ADD aa=TEA ab=M4 fc=SD wdat=TPCH go=X5')
W('X5', 'aa=TEA ab=M6 rw=SP rs=ADD post=RD16 pa=VEC0 fc=SD rd=TXH go=X6')
W('X6', 'post=RD16 pa=VEC2 fc=SD rd=TXL go=X7')
W('X7', 'wt post=RD16 pa=TX fc=SP rd=IRC au=PAP2 go=X8')
W('X8', 'post=IDLE n=2 go=X9')
W('X9', 'post=PF wt g0=CLR endi go=DEC')
W('TRACE', 'tpc=ADD aa=AU ab=M4 cnt=K k=4 vec=K kv=9 oldsr go=X0')
W('ILL',   'tpc=ADD aa=AU ab=M4 cnt=K k=4 vec=K kv=4 oldsr go=X0')
W('PRIV',  'tpc=ADD aa=AU ab=M4 cnt=K k=4 vec=K kv=8 oldsr go=X0')
W('LINEA', 'tpc=ADD aa=AU ab=M4 cnt=K k=4 vec=K kv=10 oldsr go=X0')
W('LINEF', 'tpc=ADD aa=AU ab=M4 cnt=K k=4 vec=K kv=11 oldsr go=X0')
W('TRAP',  'tpc=AUM2 cnt=K k=4 vec=TRAP oldsr go=X0')
# group 0: address error and bus error, the 14-byte frame
W('AE0', 'tpc=PCF oldsr irs g0=SET trc td=STAT sr=SETS go=AE2')
W('AE2', 'post=IDLE n=8 tea=AV aa=SP go=AE3')
W('AE3', 'post=WR16 pa=ADD aa=TEA ab=M2 fc=SD wdat=TPCL go=AE4')
W('AE4', 'post=WR16 pa=ADD aa=TEA ab=M6 fc=SD wdat=OLDSR go=AE5')
W('AE5', 'post=WR16 pa=ADD aa=TEA ab=M4 fc=SD wdat=TPCH go=AE6')
W('AE6', 'post=WR16 pa=ADD aa=TEA ab=M8 fc=SD wdat=IRS go=AE7')
W('AE7', 'post=WR16 pa=ADD aa=TEA ab=M10 fc=SD wdat=AEAL go=AE8')
W('AE8', 'post=WR16 pa=ADD aa=TEA ab=M14 fc=SD wdat=TDL go=AE9')
W('AE9', 'post=WR16 pa=ADD aa=TEA ab=M12 fc=SD wdat=AEAH vec=AEV go=AE10')
W('AE10', 'aa=TEA ab=M14 rw=SP rs=ADD post=RD16 pa=VEC0 fc=SD rd=TXH go=X6')
# an interrupt: 44 clocks
W('IRQ', 'tpc=IRQ aa=AU ab=M4 stc oldsr cnt=IPL sr=IRQ go=I1')
W('I1', 'post=IDLE n=6 tea=AV aa=SP go=I2')
W('I2', 'post=WR16 pa=ADD aa=TEA ab=M2 fc=SD wdat=TPCL go=I3')
W('I3', 'post=IACK pa=IACK rd=VEC go=I4')
W('I4', 'post=IDLE n=4 go=I5')
W('I5', 'post=WR16 pa=ADD aa=TEA ab=M6 fc=SD wdat=OLDSR go=I6')
W('I6', 'post=WR16 pa=ADD aa=TEA ab=M4 fc=SD wdat=TPCH go=X5')

# ===================================================================== MOVEQ, MOVE, MOVEA
W('MOVEQ', 'alu=PASS as=X8 az=LONG cc=ALU rw=DND rs=ALU ' + PFE)
W('MOVEA', 'sz=MOVE ea=SRC call ds=EAKS go=EAR rt=MVA2')
W('MVA2', 'wt rw=AND rs=MMV ' + PFE)
# MOVE: one entry per kind of destination, each its own continuation after the source is read
for d in ('D', 'PD', 'PDL', 'AI', 'PI', 'AL', 'AW', 'EA'):
    W(f'MOVE_{d}', f'sz=MOVE ea=SRC call ds=EAKS go=EAR rt=MV1_{d}')
W('MV1_D', 'wt alu=PASS as=TV az=ESZ cc=ALU rw=DND rs=ALU ' + PFE)
W('MV1_PD', 'wt tr=TV aa=AND ab=MSTD rw=AND rs=ADD tea=ADD alu=PASS as=TV az=ESZ cc=ALU post=PF go=MVP3')
W('MVP3', 'call ds=ESZ go=WR rt=END')
W('MV1_PDL', 'wt pcf=AU tr=TV cc=MVBLK go=MVPL1')
W('MVPL1', 'post=RD16 pa=AU fc=P rd=NIRC pcf=AU au=PAP2 tea=ADD aa=AND ab=M4 go=MVPL2')
W('MVPL2', 'post=WR16 pa=TEAP2 fc=D wdat=TRL rw=AND rs=TEA rwc=NAE alu=PASS as=TR az=LONG cc=ALU ccnae go=MVPL3')
W('MVPL3', 'post=WR16 pa=TEA fc=D wdat=TRH go=MVPL4')
W('MVPL4', 'wt ir irc endi go=DEC')
W('MV1_AI', 'wt pcf=AU tr=TV tea=AV aa=AND cc=MVAI post=WRSZ pa=AV fc=D wdat=TVSZ callb br=SZL:WR2 rt=PFEND go=PFEND')
W('MV1_PI', 'wt pcf=AU tr=TV tea=AV aa=AND cc=MVAI post=WRSZ pa=AV fc=D wdat=TVSZ callb br=SZL:WR2 rt=MVPI3 go=MVPI3')
W('MVPI3', 'aa=AND ab=STD rw=AND rs=ADD ' + PFE)
W('MV1_AL', 'wt pcf=AU tr=TV cc=MVBLK go=MVAL1')
W('MVAL1', 'wt tx=HIIRC post=EXT go=MVAL2')
W('MVAL2', 'wt tea=TXIRC br=SRCREG:MVAL3 go=MVAL5')
W('MVAL3', 'post=EXT pcf=AU go=MVAL4')
W('MVAL4', 'alu=PASS as=TR az=ESZ cc=ALUG call ds=ESZ go=WR rt=PFEND')
W('MVAL5', 'alu=PASS as=TR az=ESZ cc=ALUG call ds=ESZ go=WR rt=MVAL6')
W('MVAL6', 'post=EXT go=PFEND')
W('MV1_AW', 'wt pcf=AU tr=TV cc=MVBLK go=MVAW')
W('MVAW', 'wt tea=ADD aa=ZERO ab=X16 post=EXT go=MVW')
W('MVW', 'alu=PASS as=TR az=ESZ cc=ALUG call ds=ESZ go=WR rt=PFEND')
W('MV1_EA', 'wt pcf=AU tr=TV cc=MVBLK ea=DST call ds=EAKD go=EAN rt=MVW')

# ===================================================================== line 0: immediates, bits, MOVEP
for v in ('R', 'M'):
    W(f'IMM_{v}', f'sz=FSZ ea=SRC go=IMMA_{v}')
    W(f'IMMA_{v}', f'wt tv=IMM pcf=P2NL post=EXT br=SZL:IMML_{v} go=IMM2_{v}')
    W(f'IMML_{v}', f'wt tv=LOIRC pcf=P4 post=EXT go=IMM2_{v}')
W('IMM2_R', 'td=DNR ad=DNR go=IMM3_R')
W('IMM2_M', 'efc=FCD call ds=EAKE go=EAI rt=IMM2B')
W('IMM2B', 'call ds=ESZ go=RDD rt=IMM3_M')
W('IMM3_R', 'wt alu=FIMM as=TV ad=TD az=ESZ cc=ALU tr=ALU call go=PF rt=IMM4_R')
W('IMM3_M', 'wt alu=FIMM as=TV ad=TD az=ESZ cc=ALU tr=ALU call go=PF rt=IMM4_M')
W('IMM4_R', 'post=IDLE ns=IMML rw=DNR rs=MRGTR rwc=NCMPI endi go=DEC')
W('IMM4_M', 'br=CMPI:END call ds=ESZ go=WRX rt=END')
W('ISR',  'wt tv=IRCW post=EXT go=ISR2')
W('ISR2', 'post=IDLE n=8 sr=ISR tx=AUM2 call go=RF rt=END')
# BTST BCHG BCLR BSET: D dynamic (bit number in Dn), S static (in the extension word)
W('BITD_R', 'tx=PS as=DND go=BITR2')
W('BITS_R', 'wt tx=IRCB post=EXT go=BITR2')
W('BITR2',  'alu=BTST ad=DNR az=LONG cc=ALU call go=PF rt=BITR3')
W('BITR3',  'post=IDLE ns=BITR alu=FBIT ad=DNR az=LONG rw=DNR rs=ALU endi go=DEC')
W('BITD_I', 'tx=PS as=DND go=BITI2')
W('BITI2',  'wt tv=IRCW post=EXT pcf=P2 alu=BTST ad=IRCW az=BYTE cc=ALU go=BITI3')
W('BITI3',  'post=PF wt go=BITI4')
W('BITI4',  'post=IDLE n=2 endi go=DEC')
W('BITD_M', 'tx=PS as=DND sz=BYTE efc=FCOFS ea=SRC call ds=EAKS go=EAI rt=BITM1')
W('BITS_M', 'wt tx=IRCB post=EXT sz=BYTE efc=FCOFS ea=SRC call ds=EAKS go=EAI rt=BITM1')
W('BITM1',  'call go=RDD.0 rt=BITM2')
W('BITM2',  'wt alu=FBIT ad=TD az=BYTE cc=ALU tr=ALU call go=PF rt=BITM3')
W('BITM3',  'br=FSZ0:END call go=WR.0 rt=END')
W('MOVEP',  'wt tea=ADD aa=ANR ab=X16 post=EXT cnt=MOVEP td=ZERO br=OP7:MOVEPW go=MOVEPR')
W('MOVEPR', 'post=RD8 pa=TEA fc=D rd=TDSB tea=ADD aa=TEA ab=P2 cnt=DEC br=CNT1:MOVEPR2 go=MOVEPR')
W('MOVEPR2', 'wt rw=DND rs=MOVEP ' + PFE)
W('MOVEPW', 'post=WR8 pa=TEA fc=D wdat=MPB ad=DND tea=ADD aa=TEA ab=P2 cnt=DEC br=CNT1:PFEND go=MOVEPW')

# ===================================================================== line 4
W('CHK',  'sz=WORD ea=SRC call ds=EAKS go=EAR rt=CHK1')
W('CHK1', 'wt cc=CHK ad=DND ds=CHK go=CHKT')
W('CHKT.0', 'post=IDLE n=6 go=PFEND')
W('CHKT.1', 'oldsr tpc=AUM2 cnt=K k=8 vec=K kv=6 sr=SETS go=X1')
W('CHKT.2', 'oldsr tpc=AUM2 cnt=K k=10 vec=K kv=6 sr=SETS go=X1')
W('LEA',  'sz=LONG ea=SRC call ds=EAKS go=EAN rt=LEA2')
W('LEA2', 'post=IDLE ns=LEA rw=AND rs=TEA go=PFEND')
W('PEA',  'sz=LONG ea=SRC call ds=EAKS go=EAN rt=PEA2')
W('PEA2', 'post=IDLE ns=LEA tx=TEA br=ABS:PEA2A go=PEA2B')
W('PEA2A', 'call go=PUSH rt=PFEND')
W('PEA2B', 'call go=PF rt=PEA3')
W('PEA3', 'call go=PUSH rt=END')
# JMP, JSR: one entry per mode
for j, rt in (('JMP', 'JMP2'), ('JSR', 'JSR2')):
    if j == 'JMP':
        W('JMP_AI', 'tx=AV aa=ANR tpc=AUM2 post=RD16 pa=AV fc=P rd=IRC au=PAP2 go=JMP4')
    else:
        W('JSR_AI', 'tx=AV aa=ANR tpc=AUM2 pcf=AUM2 post=RD16 pa=AV fc=P rd=IRC au=PAP2 go=JSR3')
    W(f'{j}_D16', f'wt post=IDLE n=2 tx=ADD aa=ANR ab=X16 tpc=AU go={rt}')
    W(f'{j}_D8X', f'wt post=IDLE n=6 tx=ADD aa=ANR ab=XIX tpc=AU go={rt}')
    W(f'{j}_AW',  f'wt post=IDLE n=2 tx=ADD aa=ZERO ab=X16 tpc=AU go={rt}')
    W(f'{j}_AL',  f'wt tx=HIIRC post=EXT go={j}_AL2')
    W(f'{j}_AL2', f'wt tx=TVIRC tpc=AU go={rt}')
    W(f'{j}_PC16', f'wt post=IDLE n=2 tx=ADD aa=AUM2 ab=X16 tpc=AU go={rt}')
    W(f'{j}_PCX', f'wt post=IDLE n=6 tx=ADD aa=AUM2 ab=XIX tpc=AU go={rt}')
W('JMP2', 'call go=RF1 rt=JMP4')
W('JSR2', 'pcf=TPC call go=RF1 rt=JSR3')
W('JSR3', 'tx=TPC call go=PUSH rt=JMP4')
W('JMP4', 'call go=RF2 rt=END')
W('LINK',  'wt tv=SX16IRC post=EXT tx=AV aa=ANR call go=PUSH rt=LINK3')
W('LINK3', 'aa=SP rw=ANR rs=AV go=LINK4')
W('LINK4', 'aa=SP ab=TV rw=SP rs=ADD go=PFEND')
W('UNLK',  'tea=AV aa=ANR pcf=P2 post=RD16 pa=AV fc=D rd=TXH go=UNLK3')
W('UNLK3', 'post=RD16 pa=TEAP2 fc=D rd=TXL go=UNLK4')
W('UNLK4', 'wt aa=TEA ab=P4 rw=SP rs=ADD post=PF go=UNLK5')
W('UNLK5', 'rw=ANR rs=TX endi go=DEC')
W('RTS',  'tea=AV aa=SP post=RD16 pa=AV fc=D rd=TXH go=RTS3')
W('RTE',  'tea=AV aa=SP post=RD16 pa=AV fc=D rd=TDW go=RTS2')
W('RTS2', 'post=RD16 pa=TEAP2 fc=D rd=TXH tea=ADD aa=TEA ab=P2 go=RTS3')
W('RTS3', 'post=RD16 pa=TEAP2 fc=D rd=TXL go=RTS4')
W('RTS4', 'wt aa=SP ab=RTSN rw=SP rs=ADD go=RTS5')
W('RTS5', 'sr=RTX call go=RF rt=END')
W('MFSR_R', 'sz=WORD post=PF wt go=MFSR1')
W('MFSR1', 'post=IDLE n=2 rw=DNR rs=MRGSR endi go=DEC')
W('MFSR_M', 'sz=WORD efc=FCD ea=SRC call ds=EAKS go=EAI rt=MFSR2')
W('MFSR2', 'call go=RDD.1 rt=MFSR3')
W('MFSR3', 'post=PF wt go=MFSR4')
W('MFSR4', 'tr=SRW call go=WR.1 rt=END')
W('MTSR',  'sz=WORD ea=SRC call ds=EAKS go=EAR rt=MTSR1')
W('MTSR1', 'wt post=IDLE n=4 sr=MT tx=AUM2 call go=RF rt=END')
W('TST',   'sz=FSZ ea=SRC call ds=EAKS go=EAR rt=TST1')
W('TST1',  'wt alu=PASS as=TV az=ESZ cc=ALU ' + PFE)
W('TAS_R', 'alu=TAS ad=DNR az=BYTE cc=ALU rw=DNR rs=ALU ' + PFE)
W('TAS_M', 'sz=BYTE efc=FCD ea=SRC call ds=EAKS go=EAI rt=TAS1')
W('TAS1',  'call go=RDD.0 rt=TAS2')
W('TAS2',  'wt post=IDLE n=2 alu=TAS ad=TD az=BYTE cc=ALU tr=ALU call go=WR.0 rt=PFEND')
W('UN_R',  'sz=FSZ alu=FUN as=DNR ad=ZERO az=FSZ cc=ALU tr=ALU post=PF wt go=UN3R')
W('UN3R',  'post=IDLE ns=L2 rw=DNR rs=MRGTR endi go=DEC')
W('UN_M',  'sz=FSZ efc=FCD ea=SRC call ds=EAKS go=EAI rt=UN1')
W('UN1',   'call ds=ESZ go=RDD rt=UN2')
W('UN2',   'wt alu=FUN as=TD ad=ZERO az=ESZ cc=ALU tr=ALU call go=PF rt=UN3M')
W('UN3M',  'call ds=ESZ go=WRX rt=END')
W('NBCD_R', 'sz=BYTE alu=SBCD as=DNR ad=ZERO az=BYTE cc=ALU tr=ALU post=PF wt go=NB3R')
W('NB3R',  'post=IDLE n=2 rw=DNR rs=MRGTR endi go=DEC')
W('NBCD_M', 'sz=BYTE efc=FCD ea=SRC call ds=EAKS go=EAI rt=NB1')
W('NB1',   'call go=RDD.0 rt=NB2')
W('NB2',   'wt alu=SBCD as=TD ad=ZERO az=BYTE cc=ALU tr=ALU call go=PF rt=NB3')
W('NB3',   'call go=WR.0 rt=END')
W('SWAP',  'alu=SWAP ad=DNR az=LONG cc=ALU rw=DNR rs=ALU ' + PFE)
W('EXTW',  'alu=EXTW ad=DNR az=WORD cc=ALU rw=DNR rs=ALU ' + PFE)
W('EXTL',  'alu=EXTL ad=DNR az=LONG cc=ALU rw=DNR rs=ALU ' + PFE)
# MOVEM: LD memory to registers, ST registers to memory
for v, nxt in (('LD_PI', 'MMRT.0'), ('ST_PD', 'MMPDT.1')):
    W(f'MM_{v}', f'sz=MM ea=SRC wt list=IRC post=EXT pcf=PAP2 efc=FCOFS tea=AV aa=ANR go={"MMR" if v == "LD_PI" else "MMPDT.1"}')
W('MM_LD_EA', 'sz=MM ea=SRC wt list=IRC post=EXT pcf=PAP2 efc=FCOFS call ds=EAKS go=EAN rt=MM1L')
W('MM_ST_EA', 'sz=MM ea=SRC wt list=IRC post=EXT pcf=PAP2 efc=FCOFS call ds=EAKS go=EAN rt=MM1S')
W('MM1L', 'pcf=AU go=MMR')
W('MM1S', 'pcf=AU go=MMWT.1')
W('MMR',    'bonly br=LISTZ:MMREND post=RD16 pa=TEA fc=E rd=RDSZV idx=LOW ds=ESZ go=MMRT')
W('MMRT.2', 'post=RD16 pa=TEAP2 fc=E rd=TVL go=MMRT.1')
W('MMRT.1', 'wt rw=IDX rs=MMV list=CLRIDX tea=ADD aa=TEA ab=P24SZ bonly br=LNEXTZ:MMREND post=RD16 pa=ADD fc=E rd=RDSZV idx=NEXT ds=ESZ go=MMRT')
W('MMREND', 'post=RD16 pa=TEA fc=E rd=NONE rw=ANR rs=TEA rwc=FM3 go=PFEND')
W('MMPDT.1', 'bonly br=LISTZ:MMPDE list=CLRLOW as=R15L tr=PS tea=ADD aa=TEA ab=MSZ post=WR16 pa=TEAM2 fc=E wdat=PSL ds=ESZ go=MMPDT')
W('MMPDT.2', 'post=WR16 pa=TEA fc=E wdat=TRH go=MMPDT.1')
W('MMPDE', 'rw=ANR rs=ADD aa=TEA ab=P24SZ go=PFEND')
W('MMWT.1', 'bonly br=LISTZ:PFEND list=CLRLOW as=LOW tr=PS post=WR16 pa=TEA fc=E wdat=PSSZ tea=ADD aa=TEA ab=P2 ds=ESZ go=MMWT')
W('MMWT.2', 'post=WR16 pa=TEA fc=E wdat=TRL tea=ADD aa=TEA ab=P2 go=MMWT.1')
W('USP_TO',   'osp aa=ANR go=PFEND')
W('USP_FROM', 'rw=ANR rs=OSP go=PFEND')
W('RESET', 'post=IDLE n=128 rsto go=PFEND')
W('STOP',  'wt sr=IRC post=IDLE n=4 stp endi go=DEC')
W('TRAPV', 'br=V:TRAPV1 go=PFEND')
W('TRAPV1', 'tpc=AUM2 oldsr sr=SETS call go=PF rt=TRAPV2')
W('TRAPV2', 'vec=K kv=7 cnt=K k=0 go=X0')

# ===================================================================== line 5: Scc, DBcc, ADDQ, SUBQ
W('SCC_R', 'sz=BYTE tr=CCFF post=PF wt go=SCC1')
W('SCC1',  'post=IDLE ns=SCC rw=DNR rs=MRGTR endi go=DEC')
W('SCC_M', 'sz=BYTE tr=CCFF efc=FCD ea=SRC call ds=EAKS go=EAI rt=SCC2')
W('SCC2',  'call go=RDD.0 rt=SCC3')
W('SCC3',  'post=PF wt go=SCC4')
W('SCC4',  'call go=WR.0 rt=END')
W('DB',    'br=CC:DBT go=DBF')
W('DBT',   'post=IDLE n=4 go=DBT2')
W('DBT2',  'wt post=EXT go=PFEND')
W('DBF',   'tv=ADDW aa=DNR ab=M1 post=IDLE n=2 br=DNRW0:DBEXP go=DBBR')
W('DBBR',  'wt pcf=AU tx=ADD aa=AUM2 ab=X16 call go=RF rt=DBBR2')
W('DBBR2', 'rw=DNR rs=MRGTVW endi go=DEC')
W('DBEXP', 'wt pcf=AU tpc=AU tx=ADD aa=AUM2 ab=X16 call go=RF1 rt=DBEXP2')
W('DBEXP2', 'rw=DNR rs=MRGTVW tx=TPC call go=RF rt=END')
W('AQ_A',  'sz=FSZ tv=Q post=PF wt go=AQA2')
W('AQA2',  'post=IDLE n=4 alu=FQ as=TV ad=ANR az=LONG rw=ANR rs=ALU endi go=DEC')
W('AQ_D',  'sz=FSZ alu=FQ as=Q ad=DNR az=FSZ cc=ALU tr=ALU post=PF wt go=AQD2')
W('AQD2',  'post=IDLE ns=L4 rw=DNR rs=MRGTR endi go=DEC')
W('AQ_M',  'sz=FSZ tv=Q efc=FCD ea=SRC call ds=EAKS go=EAI rt=AQM1')
W('AQM1',  'call ds=ESZ go=RDD rt=AQM2')
W('AQM2',  'wt alu=FQ as=TV ad=TD az=ESZ cc=ALU tr=ALU call go=PF rt=AQM3')
W('AQM3',  'call ds=ESZ go=WRX rt=END')

# ===================================================================== line 6: Bcc, BRA, BSR
W('BSRW', 'wt post=IDLE n=2 tx=AU td=ADD aa=AUM2 ab=X16 call go=PUSH rt=BSR2')
W('BSRB', 'post=IDLE n=2 tx=AUM2 td=ADD aa=AUM2 ab=X8 call go=PUSH rt=BSR2')
W('BSR2', 'tx=TD pcf=TD call go=RF rt=END')
W('BCCW', 'wt post=IDLE ns=BCC tx=ADD aa=AUM2 ab=X16 callb br=CC:RF rt=END go=BCCN')
W('BCCN', 'wt post=EXT go=PFEND')
W('BCCB', 'post=IDLE ns=BCC tx=ADD aa=AUM2 ab=X8 callb br=CC:RF rt=END go=PFEND')

# ===================================================================== lines 8, 9, B, C, D
W('DIV',   'sz=WORD ea=SRC call ds=EAKS go=EAR rt=DIV1')
W('DIV1',  'wt br=DIVZ:DIVZE go=DIV2')
W('DIVZE', 'cc=DIVZ go=DIVZE2')
W('DIVZE2', 'oldsr tpc=AUM2 cnt=K k=8 vec=K kv=5 go=X0')
W('DIV2',  'post=IDLE ns=DIV0 ad=DND unit=DIVGO br=DIVOV:DIVOVF go=DIVW')
W('DIVOVF', 'cc=DIVOV go=PFEND')
W('DIVW',  'br=DIVDONE:DIVF go=DIVW')
W('DIVF',  'post=IDLE ns=DIVR go=DIVF2')
W('DIVF2', 'cc=DIVF rw=DND rs=DIV rwc=NDIVF go=PFEND')
W('MUL',   'sz=WORD ea=SRC call ds=EAKS go=EAR rt=MUL1')
W('MUL1',  'wt tr=MUL ad=DND cnt=MULPOP call go=PF rt=MUL2')
W('MUL2',  'post=IDLE ns=MUL alu=PASS as=TR az=LONG cc=ALU rw=DND rs=TR endi go=DEC')
W('XR_BCD', 'sz=BYTE alu=FX as=DNR ad=DND az=BYTE cc=ALU tr=ALU post=PF wt go=XR2')
W('XR_X',  'sz=FSZ alu=FX as=DNR ad=DND az=FSZ cc=ALU tr=ALU post=PF wt go=XR2')
W('XR2',   'post=IDLE ns=XR rw=DND rs=MRGTR endi go=DEC')
W('XM_BCD', 'sz=BYTE post=IDLE n=2 pcf=P2 go=XB1')
W('XM_X',  'sz=FSZ post=IDLE n=2 pcf=P2 br=SZFL:XL1 go=XB1')
W('XB1',   'aa=ANR ab=MSTR rw=ANR rs=ADD tea=ADD efc=FCD call ds=ESZ go=RDV rt=XB2')
W('XB2',   'aa=AND ab=MSTD rw=AND rs=ADD tea=ADD call ds=ESZ go=RDD rt=XB3')
W('XB3',   'wt alu=FX as=TV ad=TD az=ESZ cc=ALU tr=ALU call go=PF rt=XB4')
W('XB4',   'call ds=ESZ go=WR rt=END')
W('XL1',   'post=RD16 pa=ADD aa=ANR ab=M2 fc=D rd=TVL rw=ANR rs=ADD rwc=NAE go=XL2')
W('XL2',   'post=RD16 pa=ADD aa=ANR ab=M2 fc=D rd=TVH rw=ANR rs=ADD go=XL3')
W('XL3',   'post=RD16 pa=ADD aa=AND ab=M2 fc=D rd=TDL rw=AND rs=ADD rwc=NAE go=XL4')
W('XL4',   'post=RD16 pa=ADD aa=AND ab=M2 fc=D rd=TDH rw=AND rs=ADD tea=ADD go=XL5')
W('XL5',   'wt alu=FX as=TV ad=TD az=LONG cc=ALU tr=ALU go=XL5B')
W('XL5B',  'post=WR16 pa=TEAP2 fc=D wdat=TRL go=XL6')
W('XL6',   'post=PF wt go=XL7')
W('XL7',   'post=WR16 pa=TEA fc=D wdat=TRH endi go=DEC')
W('ADDA',  'sz=DMODE ea=SRC call ds=EAKS go=EAR rt=ADDA1')
W('ADDA1', 'wt post=PF go=ADDA2')
W('ADDA2', 'post=IDLE ns=ADDA alu=FA as=SXTVZ ad=AND az=LONG rw=AND rs=ALU endi go=DEC')
W('AR',    'sz=FSZ ea=SRC call ds=EAKS go=EAR rt=AR1')
W('AR1',   'wt alu=FLINE as=TV ad=DND az=ESZ cc=ALU tr=ALU post=PF go=AR2')
W('AR2',   'post=IDLE ns=ARL rw=DND rs=MRGTR endi go=DEC')
W('ARM',   'sz=FSZ efc=FCD ea=SRC call ds=EAKS go=EAI rt=ARM0')
W('ARM0',  'call ds=ESZ go=RDD rt=ARM1')
W('ARM1',  'wt alu=FLINE as=DND ad=TD az=ESZ cc=ALU tr=ALU call go=PF rt=ARM2')
W('ARM2',  'call ds=ESZ go=WRX rt=END')
W('CMPA',  'sz=DMODE ea=SRC call ds=EAKS go=EAR rt=CMPA1')
W('CMPA1', 'wt alu=CMP as=SXTVZ ad=AND az=LONG cc=ALU post=PF go=CMPA2')
W('CMPA2', 'post=IDLE n=2 endi go=DEC')
W('CMP',   'sz=FSZ ea=SRC call ds=EAKS go=EAR rt=CMP1')
W('CMP1',  'wt alu=CMP as=TV ad=DND az=ESZ cc=ALU post=PF br=SZL:CMPA2 go=END')
W('CMPM',  'sz=FSZ efc=FCD go=CMPM1')
W('CMPM1', 'pcf=P2 tea=AV aa=ANR ab=CMPS rw=ANR rs=ADD rwc=CMPM post=RDSZ pa=AV fc=D rd=RDSZV br=SZL:CMPML2 go=CMPM2')
W('CMPML2', 'post=RD16 pa=TEAP2 fc=D rd=TVL go=CMPM2')
W('CMPM2', 'aa=ANR ab=P4 rw=ANR rs=ADD rwc=L go=CMPM3')
W('CMPM3', 'tea=AV aa=AND call ds=ESZ go=RDD rt=CMPM4')
W('CMPM4', 'aa=AND ab=STD rw=AND rs=ADD go=CMPM5')
W('CMPM5', 'wt alu=CMP as=TV ad=TD az=ESZ cc=ALU go=PFEND')
W('EOR_R', 'sz=FSZ alu=EOR as=DNR ad=DND az=FSZ cc=ALU tr=ALU post=PF wt go=EOR1')
W('EOR1',  'post=IDLE ns=L4 rw=DNR rs=MRGTR endi go=DEC')
W('EOR_M', 'sz=FSZ efc=FCD ea=SRC call ds=EAKS go=EAI rt=EORM')
W('EORM',  'call ds=ESZ go=RDD rt=EORM1')
W('EORM1', 'wt alu=EOR as=TD ad=DND az=ESZ cc=ALU tr=ALU call go=PF rt=EORM2')
W('EORM2', 'call ds=ESZ go=WRX rt=END')
W('EXG_DD', 'aa=DNR as=DND tx=PS rw=DND rs=AV go=EXG2D')
W('EXG2D', 'rw=DNR rs=TX post=PF wt go=EXG3')
W('EXG_AA', 'aa=ANR as=AND tx=PS rw=AND rs=AV go=EXG2A')
W('EXG_DA', 'aa=ANR as=DND tx=PS rw=DND rs=AV go=EXG2A')
W('EXG2A', 'rw=ANR rs=TX post=PF wt go=EXG3')
W('EXG3',  'post=IDLE n=2 endi go=DEC')

# ===================================================================== line E: shifts and rotates
W('SHM',  'sz=WORD efc=FCD ea=SRC call ds=EAKS go=EAI rt=SHM0')
W('SHM0', 'call go=RDD.1 rt=SHM1')
W('SHM1', 'wt cc=SHM tr=SHM call go=PF rt=SHM2')
W('SHM2', 'call go=WR.1 rt=END')
W('SHR',  'sz=FSZ cnt=SHC ad=DND post=PF wt go=SH2')
W('SH2',  'post=IDLE ns=SHIFT as=DNR unit=SHGO go=SHW')
W('SHW',  'br=SHDONE:SHF go=SHW')
W('SHF',  'cc=SHR rw=DNR rs=SH endi go=DEC')

# ===================================================================== the assembler
MERGE = {'MRGTR', 'MRGTVW', 'MRGSR', 'MOVEP', 'SH', 'ALU'}
RW_AD = {'DNR': 'DNR', 'DND': 'DND', 'ANR': 'ANR', 'AND': 'AND'}

def assemble():
    fv = {name: vals.split() for name, vals in FIELDS}
    labels = {}
    for lab, d in WORDS:
        if lab in labels: sys.exit(f'{lab}: defined twice')
        labels[lab] = d
    # placement: tables at aligned addresses, then the rest
    addr = {}; used = set(); nxt = 0
    for t, size in sorted(TABLES.items(), key=lambda x: -x[1]):
        while nxt % size: nxt += 1
        addr[t] = nxt
        for i in range(size):
            if f'{t}.{i}' in labels: addr[f'{t}.{i}'] = nxt + i
            used.add(nxt + i)
        nxt += size
    a = 0
    for lab, _ in WORDS:
        if lab in addr: continue
        while a in used: a += 1
        addr[lab] = a; used.add(a); a += 1
    size = max(used) + 1
    abits = max(9, (size - 1).bit_length())
    # field layout
    layout = []; pos = 0
    for name, vals in FIELDS:
        w = max(1, (len(vals.split()) - 1).bit_length()); layout.append((name, pos, w)); pos += w
    for f in FLAGS: layout.append((f, pos, 1)); pos += 1
    for f, w in NUMS.items(): layout.append((f, pos, w)); pos += w
    for f in ('na', 'nb', 'rt'): layout.append((f, pos, abits)); pos += abits
    width = pos
    lay = {n: (p, w) for n, p, w in layout}
    rom = [0] * size
    hlt_word = None
    for lab, d in WORDS:
        d = dict(d)
        if d.get('post') in ('EXT', 'PF'):
            d.setdefault('pa', 'AU'); d.setdefault('fc', 'P'); d.setdefault('rd', 'IRC'); d.setdefault('au', 'PAP2')
        if d.get('rs') in MERGE and d.get('rw') in RW_AD:
            want = RW_AD[d['rw']]
            if d.get('ad', want) != want and d.get('rs') != 'ALU':
                sys.exit(f'{lab}: merge into {d["rw"]} but ad={d["ad"]}')
            if d.get('rs') != 'ALU': d['ad'] = want
            elif 'ad' in d and d['ad'] != want and d.get('alu') not in ('PASS',):
                sys.exit(f'{lab}: ALU result merged into {d["rw"]} but ad={d["ad"]}')
            elif 'ad' not in d: d['ad'] = want
        if d.get('sr', 'NONE') != 'NONE' and d.get('rw', 'NONE') != 'NONE':
            sys.exit(f'{lab}: sr and a register write in one word')
        if d.get('sr', 'NONE') != 'NONE' and d.get('cc', 'NONE') != 'NONE':
            sys.exit(f'{lab}: sr and cc in one word')
        nxt_ok = any(k in d for k in ('na', 'ret', 'dec', 'hlt'))
        if not nxt_ok: sys.exit(f'{lab}: no next word')
        v = 0
        for k, val in d.items():
            if k not in lay: sys.exit(f'{lab}: unknown field {k}')
            p, w = lay[k]
            if k in ('na', 'nb', 'rt'):
                if val not in addr: sys.exit(f'{lab}: no label {val}')
                x = addr[val]
                if k == 'na' and 'ds' in d and val not in TABLES: sys.exit(f'{lab}: dispatch to {val}, not a table')
            elif k in NUMS: x = int(val)
            elif k in FLAGS: x = 1
            else:
                if val not in fv[k]: sys.exit(f'{lab}: {k}={val}?')
                x = fv[k].index(val)
            if x >= (1 << w): sys.exit(f'{lab}: {k} too wide')
            v |= x << p
        rom[addr[lab]] = v
        if lab == 'HALT': hlt_word = v
    for i in range(size):
        if i not in [addr[l] for l, _ in WORDS]: rom[i] = hlt_word
    return addr, layout, width, rom, abits, size

def main():
    addr, layout, width, rom, abits, size = assemble()
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'rtl', 'cpu', 'm68', 'm68_ucode.vh')
    with open(out, 'w') as f:
        f.write('// mach68 -- the 68000\'s microcode, written by tools/m68uc.py: do not edit.\n')
        f.write(f'// {size} words of {width} bits.\n')
        f.write('`ifdef M68_UCODE_PARAMS\n')
        f.write(f'localparam UW = {width}, UA = {abits}, UWORDS = {size};\n')
        for name, vals in FIELDS:
            f.write('localparam ' + ', '.join(f'{name.upper()}_{v} = {i}' for i, v in enumerate(vals.split())) + ';\n')
        ents = sorted((l, a) for l, a in addr.items() if '.' not in l)
        for i in range(0, len(ents), 6):
            f.write('localparam ' + ', '.join(f'UA_{l} = {a}' for l, a in ents[i:i + 6]) + ';\n')
        f.write('`endif\n`ifdef M68_UCODE_FIELDS\n')
        for name, p, w in layout:
            if name not in FAST: f.write(f'wire [{w - 1}:0] u_{name} = uir[{p + w - 1}:{p}];\n')
        f.write('`endif\n`ifdef M68_UCODE_ROM\ninitial begin\n')
        for i, v in enumerate(rom):
            f.write(f'    urom[{i}] = {width}\'h{v:0{(width + 3) // 4}x};\n')
        f.write('end\n`endif\n')
        # the fast copy: the fields that steer the ALU, from flip-flops rather than block RAM
        fast = [(n, p, w) for n, p, w in layout if n in FAST]
        fw = sum(w for _, _, w in fast)
        f.write('`ifdef M68_UCODE_FAST\n')
        f.write(f'localparam UFW = {fw};\n(* rom_style = "logic" *) reg [UFW-1:0] urom_f [0:511];\ninitial begin\n')
        for i, v in enumerate(rom):
            x = 0; q = 0
            for n, p, w in fast: x |= ((v >> p) & ((1 << w) - 1)) << q; q += w
            f.write(f'    urom_f[{i}] = {fw}\'h{x:x};\n')
        f.write('end\n`endif\n`ifdef M68_UCODE_FASTFIELDS\n')
        q = 0
        for n, p, w in fast:
            f.write(f'wire [{w - 1}:0] u_{n} = uf[{q + w - 1}:{q}];\n'); q += w
        f.write('`endif\n')
    with open(out.replace('m68_ucode.vh', 'm68_ucode.h'), 'w') as f:
        f.write('/* mach68 -- the 68000 microcode\'s entry points, for the Verilator benches: written by tools/m68uc.py */\n')
        for l, a in sorted(addr.items()):
            if '.' not in l: f.write(f'#define UA_{l} {a}\n')
    print(f'm68_ucode.vh: {len(WORDS)} microwords in {size} addresses, {width} bits each')

if __name__ == '__main__':
    main()
