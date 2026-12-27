; LZ8S ultra-simple LZ based compressor
; -------------------------------------
;
; (c) 2025 DMSC
; Code under MIT license, see LICENSE file.
;
; Program to decompress data compressed with lz8s -x

vcount = $d40b

bmp = $a010

	org $80

src	.ds 4

        org $600

dl	dta d'ppp'
	dta $4e,a(bmp)
	:101 dta $e
	dta $4e,0,h(bmp+$1000)
	:89 dta $e
	dta $41,a(dl)


	org $2000

main	lda VCOUNT
	bmi *-3
	lda VCOUNT
	bpl *-3

	mwa #dl 560

	jsr depack

	jmp *



	org $80

src	.ds 4

	org $2000
depack
	mwa #bmp dst

        lda #<(input_data)
        sta src
        lda #>(input_data)
        sta src+1
        ; Number of compressed blocks

; src: pointer to source data
; dst: pointer to destination data
; tmp: temporary
get_literal:

	cpw src #input_end
	bcs do_end

        jsr get_count
        tay
        beq get_match
        jsr put_byte
get_match:
        jsr get_count
        tay
        beq get_literal
        jsr get_byte
        clc
        eor #$FF       ; This is needed for lz8s without '-x'
        adc dst
        sta src+2
        lda dst+1
        adc #$FF
        sta src+3
        ldx #2
        jsr put_byte
        beq get_literal

get_count:
        ldx #0

get_byte:
        lda (src,x)
        inc src,x
        bne @+
        inc src+1,x
@:
do_end: rts

put_byte:
ploop:
        jsr get_byte

        sta dst: $100
        inw dst

	dey
        bne ploop
        rts

input_data:
	ins 'wins.lz'
input_end:

	run main