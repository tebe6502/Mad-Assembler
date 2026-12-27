; LZ8S ultra-simple LZ based compressor
; -------------------------------------
;
; (c) 2025 DMSC
; Code under MIT license, see LICENSE file.
;
; Program to decompress data compressed with lz8s -x
; fast by Calude

vcount = $d40b

bmp = $a010


        org $80
src     .ds 2
dst     .ds 2
mat     .ds 2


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


depack
        mwa #input_data src
        mwa #bmp dst

literal
        lda src             ; koniec danych?
        cmp #<input_end
        lda src+1
        sbc #>input_end
        bcs done

        ldy #0
        lda (src),y         ; liczba literałów
        inw src
        tax
        beq match           ; tu Y=0

lit_loop
        lda (src),y
        sta (dst),y
        iny
        dex
        bne lit_loop

        tya                 ; src += długość
        clc
        adc src
        sta src
        bcc lit_dst
        inc src+1
	clc
lit_dst
        tya                 ; dst += długość
        ;clc
        adc dst
        sta dst
        bcc match
        inc dst+1

match
        ldy #0
        lda (src),y         ; długość dopasowania
        beq no_match
        tax
        iny
        lda (src),y         ; offset
        ;eor #$ff
        clc
        adc dst             ; mat = dst - offset - 1
        sta mat
        lda dst+1
        adc #$ff
        sta mat+1
        dey                 ; Y=0

mat_loop
        lda (mat),y         ; kopiowanie w przód, więc
        sta (dst),y         ; nakładanie (RLE) działa
        iny
        dex
        bne mat_loop

        tya                 ; dst += długość
        clc
        adc dst
        sta dst
        bcc src2
        inc dst+1
	clc
src2
        lda src             ; src += 2
        ;clc
        adc #2
        sta src
        bcc next
        inc src+1
next
        jmp literal

no_match
        inw src
        jmp literal

done    rts

	.print *-depack

input_data
        ins 'wins.lz'
input_end

	run main