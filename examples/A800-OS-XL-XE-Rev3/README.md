# A800-OS-XL/XE-Rev3
OS XL/XE Rev3 sources to compile in MADS assembler
 
Command to assemble:
```
mads Atari_XL-XE_OS_Rev.3.asm -o:Atari_XL-XE_OS_Rev.3.rom -t:Atari_XL-XE_OS_Rev.3.lab -fv:0
```

Result:

```
Assembling OS-XL/XE-Rev3 on MADS
--------------------------------
$0004 free bytes from $CB52-$CB55
$009B free bytes from $CB65-$CBFF
$800E free bytes from $57F2-$D7FF
$0002 free bytes from $DFFE-$DFFF
$000E free bytes from $E4B2-$E4BF
$0002 free bytes from $E957-$E958
$0006 free bytes from $EF65-$EF6A
$0002 free bytes from $FCD6-$FCD7
$0003 free bytes from $FFEB-$FFED
Writing object file...
18555 lines of source assembled in 3 pass
16384 bytes written to the object file
```