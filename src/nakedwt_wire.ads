------------------------------------------------------------------------------
--  NakedWT_Wire — SPARK-Safe WebTransport over HTTP/3 Wire Codec           --
--  License: Apache-2.0 | SPARK_Mode => On | Pure | Zero Heap               --
--                                                                          --
--  Implements core framing from draft-ietf-webtrans-http3 & RFC 9297:      --
--    * RFC 9000 Sec 16 QUIC variable-length integers (1/2/4/8-byte)        --
--    * HTTP/3 WebTransport SETTINGS identifiers                            --
--    * WT uni-stream (0x54) & bidi signal value (0x41) headers             --
--    * RFC 9297 HTTP Datagram Quarter-Stream-ID framing                    --
--    * Capsules: CLOSE_WT_SESSION, DRAIN_WT_SESSION, WT_MAX_DATA,          --
--      WT_MAX_STREAM_DATA, WT_MAX_STREAMS_BIDI/UNI, WT_RESET_STREAM,       --
--      WT_STOP_SENDING                                                     --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package NakedWT_Wire is
   pragma Pure;

   Max_VarInt : constant Unsigned_64 := 16#3FFF_FFFF_FFFF_FFFF#;
   Max_Datagram_Bytes : constant := 1_200;
   Max_Close_Reason   : constant := 128;

   --  HTTP/3 Settings (RFC 9297 / draft-ietf-webtrans-http3)
   Setting_H3_Datagram         : constant Unsigned_64 := 16#33#;
   Setting_Enable_Connect_Proto : constant Unsigned_64 := 16#08#;
   Setting_WT_Max_Sessions     : constant Unsigned_64 := 16#C671706A81938001#;

   --  WebTransport stream type / signal values
   Stream_Type_WT_Uni  : constant Unsigned_64 := 16#54#;
   Signal_WT_Bidi      : constant Unsigned_64 := 16#41#;

   --  Capsule types (draft-ietf-webtrans-http3)
   Capsule_Close_Session   : constant Unsigned_64 := 16#2843#;
   Capsule_Drain_Session   : constant Unsigned_64 := 16#78AE#;
   Capsule_WT_Reset_Stream : constant Unsigned_64 := 16#190B4D37#;
   Capsule_WT_Stop_Sending : constant Unsigned_64 := 16#190B4D38#;
   Capsule_WT_Max_Data     : constant Unsigned_64 := 16#190B4D3D#;
   Capsule_WT_Max_Strm_Data : constant Unsigned_64 := 16#190B4D3E#;
   Capsule_WT_Max_Strm_Bi  : constant Unsigned_64 := 16#190B4D3F#;
   Capsule_WT_Max_Strm_Uni : constant Unsigned_64 := 16#190B4D40#;

   subtype WT_Byte is Unsigned_8;
   type WT_Buffer is array (Natural range <>) of WT_Byte;
   subtype Reason_Bytes is WT_Buffer (1 .. Max_Close_Reason);

   type Codec_Status is
     (WT_OK,
      WT_Truncated,
      WT_Overflow,
      WT_Invalid);

   type Datagram_Header is record
      Quarter_Stream_ID : Unsigned_64 := 0;
      Payload_Offset    : Natural     := 0;
      Payload_Len       : Natural     := 0;
   end record;

   type Close_Capsule is record
      Error_Code : Unsigned_32 := 0;
      Reason_Len : Natural     := 0;
      Reason     : Reason_Bytes := (others => 0);
   end record;

   --  Encoded byte length of a QUIC VarInt (1, 2, 4, or 8 bytes).
   function VarInt_Encoded_Len (V : Unsigned_64) return Positive is
     (if V <= 63 then 1
      elsif V <= 16_383 then 2
      elsif V <= 1_073_741_823 then 4
      else 8)
     with Pre => V <= Max_VarInt;

   procedure Encode_VarInt
     (V       : Unsigned_64;
      Buf     : in out WT_Buffer;
      Pos     : Positive;
      Next    : out Natural;
      Status  : out Codec_Status)
     with Pre  => V <= Max_VarInt
                  and then Buf'First = 1
                  and then Buf'Last <= Natural'Last - 8
                  and then Pos <= Buf'Last,
          Post => (if Status = WT_OK then
                     Next = Pos + VarInt_Encoded_Len (V)
                     and then Next <= Buf'Last + 1
                   else
                     Next = Pos);

   procedure Decode_VarInt
     (Buf     : WT_Buffer;
      Pos     : Positive;
      Last_I  : Natural;
      Val     : out Unsigned_64;
      Next    : out Natural;
      Status  : out Codec_Status)
     with Pre  => Buf'First = 1
                  and then Last_I <= Buf'Last
                  and then Buf'Last <= Natural'Last - 8,
          Post => (if Status = WT_OK then
                     Next > Pos and then Next <= Last_I + 1
                   else
                     Next = Pos);

   --  Encode RFC 9297 HTTP Datagram: Quarter-Stream-ID + Payload.
   procedure Encode_Datagram
     (Session_Stream_ID : Unsigned_64;
      Payload           : WT_Buffer;
      Out_Buf           : out WT_Buffer;
      Out_Len           : out Natural;
      Status            : out Codec_Status)
     with Pre => (Session_Stream_ID mod 4) = 0
                 and then (Session_Stream_ID / 4) <= Max_VarInt
                 and then Payload'Length <= Max_Datagram_Bytes
                 and then Out_Buf'First = 1
                 and then Out_Buf'Length >= Max_Datagram_Bytes + 8
                 and then Out_Buf'Last <= Natural'Last - 16;

   --  Decode RFC 9297 HTTP Datagram header (returns offset & length of payload).
   procedure Decode_Datagram
     (In_Buf  : WT_Buffer;
      In_Len  : Natural;
      Hdr     : out Datagram_Header;
      Status  : out Codec_Status)
     with Pre => In_Buf'First = 1
                 and then In_Len <= In_Buf'Length
                 and then In_Buf'Last <= Natural'Last - 8;

   --  Encode CLOSE_WEBTRANSPORT_SESSION capsule (RFC draft type 0x2843).
   procedure Encode_Close_Capsule
     (Error_Code : Unsigned_32;
      Reason     : WT_Buffer;
      Out_Buf    : out WT_Buffer;
      Out_Len    : out Natural;
      Status     : out Codec_Status)
     with Pre => Reason'Length <= Max_Close_Reason
                 and then Out_Buf'First = 1
                 and then Out_Buf'Length >= Max_Close_Reason + 24
                 and then Out_Buf'Last <= Natural'Last - 16;

   --  Decode CLOSE_WEBTRANSPORT_SESSION capsule payload (after type+len or full TLV).
   procedure Decode_Close_Capsule
     (In_Buf  : WT_Buffer;
      In_Len  : Natural;
      Caps    : out Close_Capsule;
      Status  : out Codec_Status)
     with Pre => In_Buf'First = 1
                 and then In_Len <= In_Buf'Length
                 and then In_Buf'Last <= Natural'Last - 8;

   --  Encode DRAIN_WEBTRANSPORT_SESSION capsule (type 0x78AE, length 0).
   procedure Encode_Drain_Capsule
     (Out_Buf : out WT_Buffer;
      Out_Len : out Natural;
      Status  : out Codec_Status)
     with Pre => Out_Buf'First = 1
                 and then Out_Buf'Length >= 16
                 and then Out_Buf'Last <= Natural'Last - 16;

   --  Encode simple single-varint control capsule (e.g. WT_MAX_DATA / WT_MAX_STREAMS).
   procedure Encode_Limit_Capsule
     (Capsule_Type : Unsigned_64;
      Max_Value    : Unsigned_64;
      Out_Buf      : out WT_Buffer;
      Out_Len      : out Natural;
      Status       : out Codec_Status)
     with Pre => Capsule_Type <= Max_VarInt
                 and then Max_Value <= Max_VarInt
                 and then Out_Buf'First = 1
                 and then Out_Buf'Length >= 32
                 and then Out_Buf'Last <= Natural'Last - 16;

end NakedWT_Wire;
