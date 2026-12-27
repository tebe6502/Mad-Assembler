{
  LZ8S ultra-simple LZ based compressor
  -------------------------------------

  (c) 2025 DMSC
  Code under MIT license, see LICENSE file.

  Free Pascal port of lz8s.c (Claude Sonnet 5.6)
}

program lz8s;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, getopts;

const
  // Big number, used to signal invalid matches
  INFINITE_COST = High(integer) div 256;
  // Max input size: 128k
  MAX_INPUT = 128 * 1024;

type
  // Struct for LZ optimal parsing
  TLzopState = record
    lbits: integer;   // Number of bits needed to code LITERAL from position
    llen: integer;    // Literal length at position
    mbits: integer;   // Number of bits needed to code MATCH from position
    mlen: integer;    // Match length at position
    mpos: integer;    // Best match offset at position
  end;
  PLzopState = ^TLzopState;

  TLzop = record
    data: PByte;                // The data to compress
    size: integer;              // Data size
    sp: array of TLzopState;    // State at each position
    in_literal: Boolean;        // Inside literal during encoding
    bytes_literal: integer;     // Bytes encoded as literal
    bytes_matches: integer;     // Bytes encoded as matches
    bits_literal: integer;      // Bits used to encode literal lengths
    bits_matches: integer;      // Bits used to encode matches
    num_literal: integer;       // Number of literal blocks
    num_literal0: integer;      // Number of literal blocks of zero length
    num_matches: integer;       // Number of match blocks
  end;

var
  // Statistics
  stat_llen, stat_mlen, stat_moff: array of integer;

  bits_moff: integer = 8;           // Number of bits used for OFFSET
  min_mlen: integer = 1;            // Minimum match length
  max_mlen: integer = 255;          // Maximum match length
  max_llen: integer = 255;          // Maximum literal length
  zero_offset: Boolean = False;     // Do not omit offset on matches of length 0
  exor_offset: Boolean = False;     // Write inverse of offset
  zero_match_cost: integer = 0;     // Cost of a zero-length match
  max_off: integer = 256;           // Maximum offset (1 shl bits_moff)

///////////////////////////////////////////////////////
// Bit encoding functions
procedure add_byte(b: TStream; value: integer);
var
  x: Byte;
begin
  x := value and $FF;
  b.WriteBuffer(x, 1);
end;

///////////////////////////////////////////////////////
// LZ8S compression functions
function MaxInt2(a, b: integer): integer; inline;
begin
  if a > b then Result := a else Result := b;
end;

function get_mlen(a, b: PByte; limit: integer): integer; inline;
var
  i: integer;
begin
  i := 0;
  while (i < limit) and (a[i] = b[i]) do
    Inc(i);
  Result := i;
end;

// Returns maximal match length (and match position) at pos.
function match(data: PByte; pos, size: integer; out mpos: integer): integer;
var
  i, ml, mlen, mxlen: integer;
begin
  mpos := 0;
  mxlen := -MaxInt2(-max_mlen, pos - size);   // min(max_mlen, size - pos)
  mlen := 0;
  for i := MaxInt2(pos - max_off, 0) to pos - 1 do
  begin
    ml := get_mlen(data + pos, data + i, mxlen);
    if ml > mlen then
    begin
      mlen := ml;
      mpos := pos - i;
      if mlen >= mxlen then
        Exit(mlen);
    end;
  end;
  Result := mlen;
end;

// Returns the cost of writing this length
function mlen_cost(l: integer): integer;
begin
  if l > max_mlen then
    Result := INFINITE_COST
  else if (max_mlen > 255) and (l > 127) then
    Result := 16                              // Two byte length
  else
    Result := 8;
end;

// Returns the cost of writing the match offset
function moff_cost(o: integer): integer;
begin
  if (o > max_off) or (o < 1) then
    Result := INFINITE_COST
  else if bits_moff = 0 then
    Result := 0
  else if bits_moff <= 8 then
    Result := 8
  else
    Result := 16;
end;

// Returns the cost of writing this length
function llen_cost(l: integer): integer;
var
  bits: integer;
begin
  if l = 0 then
    Exit(0);
  bits := 0;
  while l > max_llen do
  begin
    // Encode a match of zero length plus the max length
    Inc(bits, 8 + zero_match_cost);
    Dec(l, max_llen);
  end;
  // Two byte length
  if (max_llen > 255) and (l > 127) then
    Inc(bits, 8);
  Result := 8 + bits;
end;

procedure lzop_init(out lz: TLzop; data: PByte; size: integer);
begin
  lz := Default(TLzop);
  lz.data := data;
  lz.size := size;
  SetLength(lz.sp, size + 1);       // SetLength zeroes the memory
  zero_match_cost := mlen_cost(0);
  if zero_offset then
    Inc(zero_match_cost, moff_cost(1));
end;

procedure lzop_backfill(var lz: TLzop);
var
  pos, i, l, ml, mp, lbits, mbits, bestm: integer;
  cur, nxt: PLzopState;
begin
  if lz.size = 0 then
    Exit;

  // Initialize the last entry: at end, we can assume a literal of size 0
  cur := @lz.sp[lz.size];
  cur^.llen := 0;
  cur^.lbits := 0;
  cur^.mlen := 0;
  cur^.mpos := 0;
  cur^.mbits := INFINITE_COST;

  // Go backwards in file storing best parsing
  for pos := lz.size - 1 downto 0 do
  begin
    cur := @lz.sp[pos];

    // Init literal case, best of two cases:
    ml := 0;
    cur^.lbits := INFINITE_COST;
    cur^.llen := 0;

    //  LITERAL after this literal,
    //  encode 1 byte of literal plus updating the literal length.
    for i := 1 to 5 do
    begin
      if pos + i > lz.size then
        Break;
      nxt := @lz.sp[pos + i];
      if ml < nxt^.llen + i then
        ml := nxt^.llen + i;
      lbits := nxt^.lbits + 8 * i - llen_cost(nxt^.llen) + llen_cost(nxt^.llen + i);
      if lbits < cur^.lbits then
      begin
        cur^.lbits := lbits;
        cur^.llen := nxt^.llen + i;
      end;
    end;

    //  MATCH after N bytes of literal,
    //  encode 1 byte of literal plus the full match, search up to max
    //  "available" literal length
    for i := 1 to ml - 1 do
    begin
      nxt := @lz.sp[pos + i];
      mbits := nxt^.mbits + 8 * i + llen_cost(i);
      if mbits < cur^.lbits then
      begin
        cur^.llen := i;
        cur^.lbits := mbits;
      end;
    end;

    // Check all possible match lengths, store best
    ml := match(lz.data, pos, lz.size, mp);
    bestm := INFINITE_COST;
    cur^.mbits := INFINITE_COST;
    cur^.mpos := mp;
    for l := min_mlen to ml do
    begin
      nxt := @lz.sp[pos + l];

      // MATCH after: if we land in another MATCH, we need to encode a new
      // literal of length 0 there, so adds a byte
      mbits := nxt^.mbits + llen_cost(1) + moff_cost(mp) + mlen_cost(l);
      // LITERAL after
      lbits := nxt^.lbits + moff_cost(mp) + mlen_cost(l);

      if lbits <= bestm then
      begin
        bestm := lbits;
        cur^.mlen := l;
        cur^.mbits := bestm;
      end;
      if mbits <= bestm then
      begin
        bestm := mbits;
        cur^.mlen := l;
        cur^.mbits := bestm;
      end;
    end;
  end;
end;

procedure debug_encode(const lz: TLzop; sz: integer);
var
  in_literal: Boolean;
  pos, cm, extra_cost, len, cost, mpos: integer;
  cur: PLzopState;
begin
  in_literal := False;
  pos := 0;
  while pos < sz do
  begin
    cur := @lz.sp[pos];
    if cur^.mbits >= INFINITE_COST then cm := -1 else cm := cur^.mbits;
    Write(StdErr, Format('[%.4x]: (%6d:%6d) ', [pos, cur^.lbits, cm]));
    if in_literal then extra_cost := zero_match_cost else extra_cost := 0;

    if cur^.lbits + extra_cost <= cur^.mbits then
    begin
      len := cur^.llen;
      cost := llen_cost(len) + len * 8;
      if in_literal then
      begin
        Write(StdErr, Format('M0 (%4d)'#10'                        ',
                             [zero_match_cost div 8]));
        Inc(cost, zero_match_cost);
      end;
      WriteLn(StdErr, Format('L %3d %4d | %6d -%5d ->%6d',
              [len, llen_cost(len) div 8 + len,
               cur^.lbits, cost, cur^.lbits - cost]));
      Inc(pos, len);
      in_literal := True;
    end
    else
    begin
      mpos := cur^.mpos;
      len := cur^.mlen;
      cost := mlen_cost(len) + moff_cost(mpos);
      if not in_literal then
      begin
        Write(StdErr, Format('L0 (%4d)'#10'                        ',
                             [llen_cost(0)]));
        Inc(cost, llen_cost(0));
      end;
      WriteLn(StdErr, Format('M %3d %4d | %6d -%5d ->%6d',
              [len, (mlen_cost(len) + moff_cost(mpos)) div 8,
               cur^.mbits, cost, cur^.mbits - cost]));
      Inc(pos, len);
      in_literal := False;
    end;
  end;
end;

// Writes a length, using two bytes for long values if the format allows it
procedure code_length(b: TStream; len, limit: integer; var bits: integer);
begin
  if (len > 127) and (limit > 255) then
  begin
    add_byte(b, $80 or len);
    add_byte(b, (len shr 7) - 1);
    Inc(bits, 16);
  end
  else
  begin
    add_byte(b, len);
    Inc(bits, 8);
  end;
end;

procedure code_match(b: TStream; var lz: TLzop; len, off: integer);
var
  bits: Pinteger;
begin
  // Keep statistics as a match if len > 0, literal otherwise
  if len <> 0 then
    bits := @lz.bits_matches
  else
    bits := @lz.bits_literal;

  code_length(b, len, max_mlen, bits^);

  if (len <> 0) or zero_offset then
  begin
    if exor_offset then
      off := off xor (max_off - 1);
    if bits_moff <> 0 then
    begin
      add_byte(b, off);
      Inc(bits^, 8);
    end;
    if bits_moff > 8 then
    begin
      add_byte(b, off shr 8);
      Inc(bits^, 8);
    end;
  end;
end;

function lzop_encode(b: TStream; var lz: TLzop; pos, lpos, offset_rel: integer): integer;
var
  cur: PLzopState;
  extra_cost, len, mpos, mlen: integer;
begin
  if pos <= lpos then
  begin
    // We are skipping, output byte if the skip is a literal
    if lz.in_literal then
    begin
      add_byte(b, lz.data[pos]);
      Inc(lz.bytes_literal);
    end
    else
      Inc(lz.bytes_matches);
    Exit(lpos);
  end;

  // Encode best from filled table
  cur := @lz.sp[pos];
  if lz.in_literal then extra_cost := zero_match_cost else extra_cost := 0;

  if cur^.lbits + extra_cost <= cur^.mbits then
  begin
    // Literal just encode the byte
    len := cur^.llen;
    if len > max_llen then
      len := max_llen;
    // Already on literal - encode a zero length match to terminate
    if lz.in_literal then
    begin
      code_match(b, lz, 0, 0);
      Inc(lz.num_matches);
    end;
    // Encode new literal count
    code_length(b, len, max_llen, lz.bits_literal);
    Inc(stat_llen[len]);
    // And first literal
    add_byte(b, lz.data[pos]);
    Inc(lz.bytes_literal);
    lz.in_literal := True;
    Inc(lz.num_literal);
    Result := pos + len - 1;
  end
  else
  begin
    mpos := cur^.mpos;
    mlen := cur^.mlen;
    Inc(stat_mlen[mlen]);
    Inc(stat_moff[mpos]);
    if offset_rel < 0 then
      mpos := (mpos - 1) and $FFFF
    else
      mpos := (pos + offset_rel - mpos) and $FFFF;
    if not lz.in_literal then
    begin
      // Already on match - encode a zero length literal
      add_byte(b, 0);
      Inc(stat_llen[0]);
      Inc(lz.bits_matches, 8);
      Inc(lz.num_literal0);
    end;
    code_match(b, lz, mlen, mpos);
    Inc(lz.bytes_matches);
    lz.in_literal := False;
    Inc(lz.num_matches);
    Result := pos + mlen - 1;
  end;
end;

///////////////////////////////////////////////////////
var
  prog_name: string;

procedure cmd_error(const msg: string);
begin
  WriteLn(StdErr, prog_name, ': error, ', msg);
  WriteLn(StdErr, 'Try ''', prog_name, ' -h'' for help.');
  Halt(1);
end;

procedure usage;
begin
  WriteLn(StdErr, 'LZ8S-X ultra-simple LZ based compressor - by dmsc.');
  WriteLn(StdErr);
  WriteLn(StdErr, 'Usage: ', prog_name, ' [options] <input_file> <output_file>');
  WriteLn(StdErr);
  WriteLn(StdErr, 'If output_file is omitted, write to standard output, and if');
  WriteLn(StdErr, 'input_file is also omitted, read from standard input.');
  WriteLn(StdErr);
  WriteLn(StdErr, 'Options:');
  WriteLn(StdErr, '  -o BITS  Sets match offset bits (default = ', bits_moff, ').');
  WriteLn(StdErr, '  -l NUM   Sets max literal run length (default = ', max_llen, ').');
  WriteLn(StdErr, '  -m NUM   Sets max match run length (default = ', max_mlen, ').');
  WriteLn(StdErr, '  -A ADDR  Encode position relative to address instead of offset.');
  WriteLn(StdErr, '  -n       Do not omit match offset on zero match length.');
  WriteLn(StdErr, '  -x       Write offsets with bits inverted.');
  WriteLn(StdErr, '  -v       Shows match length/offset statistics.');
  WriteLn(StdErr, '  -d       Shows debug information on compression chain.');
  WriteLn(StdErr, '  -q       Don''t show detailed compression stats.');
  WriteLn(StdErr, '  -h       Shows this help.');
  Halt(1);
end;

function open_file(const name, kind: string; mode: Word): TFileStream;
begin
  Result := nil;
  try
    Result := TFileStream.Create(name, mode);
  except
    on E: EStreamError do
    begin
      WriteLn(StdErr, prog_name, ': can''t open ', kind, ' file ''', name,
              ''': ', E.Message);
      Halt(1);
    end;
  end;
end;

///////////////////////////////////////////////////////
var
  data: array of Byte;
  lz: TLzop;
  input, output: TStream;
  packed_data: TMemoryStream;
  sz, got, pos, lpos, i, limit, total, bits: integer;
  show_stats: integer = 1;
  offset_rel: integer = -1;
  print_debug: Boolean = False;
  opt: Char;
  total1, total2, ratio: Double;

function stat_at(const a: array of integer; idx: integer): integer;
begin
  if idx <= High(a) then Result := a[idx] else Result := 0;
end;

begin
  prog_name := ParamStr(0);

  repeat
    opt := GetOpt('hqvnxdo:l:m:A:');
    case opt of
      EndOfOptions: ;
      'o': bits_moff := StrToIntDef(OptArg, 0);
      'l': max_llen := StrToIntDef(OptArg, 0);
      'm': max_mlen := StrToIntDef(OptArg, 0);
      // Accepts decimal, 0x600 and $600
      'A': if not TryStrToInt(OptArg, offset_rel) then
             cmd_error('invalid address');
      'd': print_debug := True;
      'x': exor_offset := True;
      'n': zero_offset := True;
      'v': show_stats := 2;
      'q': show_stats := 0;
    else
      usage;
    end;
  until opt = EndOfOptions;

  // Check option values
  if (max_mlen < 1) or (max_mlen > 32895) then
    cmd_error('max match run length should be from 1 to 32895');
  if (max_llen < 1) or (max_llen > 32895) then
    cmd_error('max literal run length should be from 1 to 32895');
  if (bits_moff < 0) or (bits_moff > 16) then
    cmd_error('match offset bits should be from 0 to 16');
  if bits_moff = 8 then
  begin
    if offset_rel > $FF then
      cmd_error('relative address should be less than 256 with 8 bit offsets');
  end
  else if bits_moff = 16 then
  begin
    if offset_rel > $FFFF then
      cmd_error('relative address should be less than 65536');
  end
  else if offset_rel >= 0 then
    cmd_error('relative address works only with 8 or 16 bit offsets');

  // OptInd is the index of the first non-option parameter
  if OptInd < ParamCount - 1 then
    cmd_error('too many arguments: one input file and one output file expected');

  max_off := 1 shl bits_moff;

  // Alloc statistic arrays
  SetLength(stat_llen, max_llen + 1);
  SetLength(stat_mlen, max_mlen + 1);
  SetLength(stat_moff, max_off + 1);

  // Read all data
  if OptInd <= ParamCount then
    input := open_file(ParamStr(OptInd), 'input', fmOpenRead or fmShareDenyNone)
  else
    input := THandleStream.Create(StdInputHandle);

  SetLength(data, MAX_INPUT);
  sz := 0;
  repeat
    got := input.Read(data[sz], MAX_INPUT - sz);
    if got > 0 then
      Inc(sz, got);
  until (got <= 0) or (sz = MAX_INPUT);
  input.Free;

  // Open output file if needed
  if OptInd < ParamCount then
    output := open_file(ParamStr(OptInd + 1), 'output', fmCreate)
  else
    output := THandleStream.Create(StdOutputHandle);

  // Init LZ state
  lzop_init(lz, @data[0], sz);
  lzop_backfill(lz);

  if print_debug then
    debug_encode(lz, sz);

  // Compress
  packed_data := TMemoryStream.Create;
  lpos := -1;
  for pos := 0 to sz - 1 do
    lpos := lzop_encode(packed_data, lz, pos, lpos, offset_rel);

  total := packed_data.Size;
  if total > 0 then
    output.WriteBuffer(packed_data.Memory^, total);
  packed_data.Free;
  output.Free;

  // Show stats
  if sz > 0 then ratio := 100.0 * total / sz else ratio := 0;
  Write(StdErr, Format('LZ8S: max offset= %d,'#9'max mlen= %d,'#9'max llen= %d,'#9,
                       [max_off, max_mlen, max_llen]));
  WriteLn(StdErr, Format('ratio: %5d / %d = %5.2f%%', [total, sz, ratio]));

  // Nothing more to report on an empty input
  if (show_stats > 0) and (sz > 0) then
  begin
    total1 := 100.0 / sz;
    total2 := 100.0 / total;
    if lz.sp[0].mbits < lz.sp[0].lbits then
      bits := lz.sp[0].mbits
    else
      bits := lz.sp[0].lbits;
    if total * 8 <> bits then
      WriteLn(StdErr, Format(' Total size estimated %d bits, difference of %d with real.',
                             [bits, total * 8 - bits]));
    WriteLn(StdErr, ' Compression Information:                Input  Output');
    WriteLn(StdErr, Format(' Number of matches blocks: %3d', [lz.num_matches]));
    WriteLn(StdErr, Format(' Number of literal blocks: %3d', [lz.num_literal]));
    WriteLn(StdErr, Format(' Number of literal skips:  %3d', [lz.num_literal0]));
    WriteLn(StdErr, Format(' Bytes encoded as matches: %5d bytes,  %4.1f%%     -',
            [lz.bytes_matches, total1 * lz.bytes_matches]));
    WriteLn(StdErr, Format(' Bytes encoded as literal: %5d bytes,  %4.1f%%   %4.1f%%',
            [lz.bytes_literal, total1 * lz.bytes_literal, total2 * lz.bytes_literal]));
    WriteLn(StdErr, Format(' Total matches overhead: %7d bits,     -     %4.1f%%',
            [lz.bits_matches, total2 * 0.125 * lz.bits_matches]));
    WriteLn(StdErr, Format(' Total literal overhead: %7d bits,     -     %4.1f%%',
            [lz.bits_literal, total2 * 0.125 * lz.bits_literal]));

    if show_stats > 1 then
    begin
      WriteLn(StdErr);
      WriteLn(StdErr, 'value'#9'  MPOS'#9'  MLEN'#9'  LLEN');
      limit := MaxInt2(max_off, MaxInt2(max_mlen, max_llen));
      for i := 0 to limit do
        WriteLn(StdErr, Format('%2d'#9'%5d'#9'%5d'#9'%5d',
                [i, stat_at(stat_moff, i), stat_at(stat_mlen, i),
                 stat_at(stat_llen, i)]));
    end;
  end;
end.
