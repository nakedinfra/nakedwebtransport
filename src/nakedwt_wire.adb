------------------------------------------------------------------------------
--  NakedWT_Wire — Implementation                                           --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package body NakedWT_Wire is

   procedure Encode_VarInt
     (V      : Unsigned_64;
      Buf    : in out WT_Buffer;
      Pos    : Positive;
      Next   : out Natural;
      Status : out Codec_Status)
   is
      L : constant Positive := VarInt_Encoded_Len (V);
   begin
      Next   := Pos;
      Status := WT_Overflow;
      if L - 1 > Buf'Last - Pos then
         return;
      end if;

      case L is
         when 1 =>
            Buf (Pos) := WT_Byte (V and 16#3F#);
         when 2 =>
            Buf (Pos)     := WT_Byte (16#40# or (Shift_Right (V, 8) and 16#3F#));
            Buf (Pos + 1) := WT_Byte (V and 16#FF#);
         when 4 =>
            Buf (Pos)     := WT_Byte (16#80# or (Shift_Right (V, 24) and 16#3F#));
            Buf (Pos + 1) := WT_Byte (Shift_Right (V, 16) and 16#FF#);
            Buf (Pos + 2) := WT_Byte (Shift_Right (V, 8)  and 16#FF#);
            Buf (Pos + 3) := WT_Byte (V and 16#FF#);
         when 8 =>
            Buf (Pos)     := WT_Byte (16#C0# or (Shift_Right (V, 56) and 16#3F#));
            Buf (Pos + 1) := WT_Byte (Shift_Right (V, 48) and 16#FF#);
            Buf (Pos + 2) := WT_Byte (Shift_Right (V, 40) and 16#FF#);
            Buf (Pos + 3) := WT_Byte (Shift_Right (V, 32) and 16#FF#);
            Buf (Pos + 4) := WT_Byte (Shift_Right (V, 24) and 16#FF#);
            Buf (Pos + 5) := WT_Byte (Shift_Right (V, 16) and 16#FF#);
            Buf (Pos + 6) := WT_Byte (Shift_Right (V, 8)  and 16#FF#);
            Buf (Pos + 7) := WT_Byte (V and 16#FF#);
         when others =>
            return;
      end case;

      Next   := Pos + L;
      Status := WT_OK;
   end Encode_VarInt;

   procedure Decode_VarInt
     (Buf    : WT_Buffer;
      Pos    : Positive;
      Last_I : Natural;
      Val    : out Unsigned_64;
      Next   : out Natural;
      Status : out Codec_Status)
   is
      First_B : WT_Byte;
      Prefix  : Unsigned_8;
      L       : Positive;
      Acc     : Unsigned_64;
   begin
      Val    := 0;
      Next   := Pos;
      Status := WT_Truncated;

      if Pos > Last_I then
         return;
      end if;

      First_B := Buf (Pos);
      Prefix  := Shift_Right (First_B, 6);
      case Prefix is
         when 0 => L := 1;
         when 1 => L := 2;
         when 2 => L := 4;
         when others => L := 8;
      end case;

      if L - 1 > Last_I - Pos then
         return;
      end if;

      Acc := Unsigned_64 (First_B and 16#3F#);
      for I in 1 .. L - 1 loop
         Acc := Shift_Left (Acc, 8) or Unsigned_64 (Buf (Pos + I));
      end loop;

      Val    := Acc;
      Next   := Pos + L;
      Status := WT_OK;
   end Decode_VarInt;

   procedure Encode_Datagram
     (Session_Stream_ID : Unsigned_64;
      Payload           : WT_Buffer;
      Out_Buf           : out WT_Buffer;
      Out_Len           : out Natural;
      Status            : out Codec_Status)
   is
      QID  : constant Unsigned_64 := Session_Stream_ID / 4;
      Next : Natural;
      St   : Codec_Status;
   begin
      Out_Buf := (others => 0);
      Out_Len := 0;
      Encode_VarInt (QID, Out_Buf, 1, Next, St);
      if St /= WT_OK or else Next > Out_Buf'Last + 1 then
         Status := WT_Overflow;
         return;
      end if;

      if Payload'Length > 0 then
         if Next > Out_Buf'Last or else Payload'Length - 1 > Out_Buf'Last - Next then
            Status := WT_Overflow;
            return;
         end if;
         for I in 0 .. Payload'Length - 1 loop
            Out_Buf (Next + I) := Payload (Payload'First + I);
         end loop;
         Out_Len := Next - 1 + Payload'Length;
      else
         Out_Len := Next - 1;
      end if;
      Status := WT_OK;
   end Encode_Datagram;

   procedure Decode_Datagram
     (In_Buf : WT_Buffer;
      In_Len : Natural;
      Hdr    : out Datagram_Header;
      Status : out Codec_Status)
   is
      QID  : Unsigned_64;
      Next : Natural;
   begin
      Hdr := (others => <>);
      if In_Len = 0 then
         Status := WT_Truncated;
         return;
      end if;
      Decode_VarInt (In_Buf, 1, In_Len, QID, Next, Status);
      if Status /= WT_OK then
         return;
      end if;
      Hdr.Quarter_Stream_ID := QID;
      Hdr.Payload_Offset    := Next;
      if Next <= In_Len then
         Hdr.Payload_Len := In_Len - Next + 1;
      else
         Hdr.Payload_Len := 0;
      end if;
      Status := WT_OK;
   end Decode_Datagram;

   procedure Encode_Close_Capsule
     (Error_Code : Unsigned_32;
      Reason     : WT_Buffer;
      Out_Buf    : out WT_Buffer;
      Out_Len    : out Natural;
      Status     : out Codec_Status)
   is
      Cap_Len : constant Unsigned_64 := Unsigned_64 (4 + Reason'Length);
      Pos     : Natural;
      Next    : Natural;
   begin
      Out_Buf := (others => 0);
      Out_Len := 0;

      Encode_VarInt (Capsule_Close_Session, Out_Buf, 1, Next, Status);
      if Status /= WT_OK or else Next > Out_Buf'Last then
         Status := WT_Overflow;
         return;
      end if;
      Pos := Next;

      Encode_VarInt (Cap_Len, Out_Buf, Pos, Next, Status);
      if Status /= WT_OK or else Next > Out_Buf'Last - 3 then
         Status := WT_Overflow;
         return;
      end if;
      Pos := Next;

      Out_Buf (Pos)     := WT_Byte (Shift_Right (Error_Code, 24) and 16#FF#);
      Out_Buf (Pos + 1) := WT_Byte (Shift_Right (Error_Code, 16) and 16#FF#);
      Out_Buf (Pos + 2) := WT_Byte (Shift_Right (Error_Code, 8)  and 16#FF#);
      Out_Buf (Pos + 3) := WT_Byte (Error_Code and 16#FF#);
      Pos := Pos + 4;

      if Reason'Length > 0 then
         if Pos > Out_Buf'Last or else Reason'Length - 1 > Out_Buf'Last - Pos then
            Status := WT_Overflow;
            return;
         end if;
         for I in 0 .. Reason'Length - 1 loop
            Out_Buf (Pos + I) := Reason (Reason'First + I);
         end loop;
         Out_Len := Pos - 1 + Reason'Length;
      else
         Out_Len := Pos - 1;
      end if;
      Status := WT_OK;
   end Encode_Close_Capsule;

   procedure Decode_Close_Capsule
     (In_Buf : WT_Buffer;
      In_Len : Natural;
      Caps   : out Close_Capsule;
      Status : out Codec_Status)
   is
      C_Type : Unsigned_64;
      C_Len  : Unsigned_64;
      Pos    : Natural;
      Next   : Natural;
      R_Len  : Natural;
   begin
      Caps := (others => <>);
      if In_Len = 0 then
         Status := WT_Truncated;
         return;
      end if;

      Decode_VarInt (In_Buf, 1, In_Len, C_Type, Next, Status);
      if Status /= WT_OK or else C_Type /= Capsule_Close_Session then
         Status := WT_Invalid;
         return;
      end if;
      Pos := Next;

      if Pos > In_Len then
         Status := WT_Truncated;
         return;
      end if;
      Decode_VarInt (In_Buf, Pos, In_Len, C_Len, Next, Status);
      if Status /= WT_OK or else C_Len < 4 then
         Status := WT_Invalid;
         return;
      end if;
      Pos := Next;

      if Pos > In_Len or else In_Len - Pos < 3 then
         Status := WT_Truncated;
         return;
      end if;
      if C_Len - 4 > Unsigned_64 (Max_Close_Reason) then
         Status := WT_Invalid;
         return;
      end if;
      R_Len := Natural (C_Len - 4);
      if R_Len > In_Len - Pos - 3 then
         Status := WT_Truncated;
         return;
      end if;

      Caps.Error_Code :=
        Shift_Left (Unsigned_32 (In_Buf (Pos)), 24)
        or Shift_Left (Unsigned_32 (In_Buf (Pos + 1)), 16)
        or Shift_Left (Unsigned_32 (In_Buf (Pos + 2)), 8)
        or Unsigned_32 (In_Buf (Pos + 3));
      Caps.Reason_Len := R_Len;
      if R_Len > 0 then
         for I in 0 .. R_Len - 1 loop
            Caps.Reason (1 + I) := In_Buf (Pos + 4 + I);
         end loop;
      end if;
      Status := WT_OK;
   end Decode_Close_Capsule;

   procedure Encode_Drain_Capsule
     (Out_Buf : out WT_Buffer;
      Out_Len : out Natural;
      Status  : out Codec_Status)
   is
      Next : Natural;
      Pos  : Natural;
   begin
      Out_Buf := (others => 0);
      Out_Len := 0;
      Encode_VarInt (Capsule_Drain_Session, Out_Buf, 1, Next, Status);
      if Status /= WT_OK or else Next > Out_Buf'Last then
         Status := WT_Overflow;
         return;
      end if;
      Pos := Next;
      Encode_VarInt (0, Out_Buf, Pos, Next, Status);
      if Status /= WT_OK then
         return;
      end if;
      Out_Len := Next - 1;
      Status  := WT_OK;
   end Encode_Drain_Capsule;

   procedure Encode_Limit_Capsule
     (Capsule_Type : Unsigned_64;
      Max_Value    : Unsigned_64;
      Out_Buf      : out WT_Buffer;
      Out_Len      : out Natural;
      Status       : out Codec_Status)
   is
      Val_Len : constant Positive := VarInt_Encoded_Len (Max_Value);
      Pos     : Natural;
      Next    : Natural;
   begin
      Out_Buf := (others => 0);
      Out_Len := 0;

      Encode_VarInt (Capsule_Type, Out_Buf, 1, Next, Status);
      if Status /= WT_OK or else Next > Out_Buf'Last then
         Status := WT_Overflow;
         return;
      end if;
      Pos := Next;

      Encode_VarInt (Unsigned_64 (Val_Len), Out_Buf, Pos, Next, Status);
      if Status /= WT_OK or else Next > Out_Buf'Last then
         Status := WT_Overflow;
         return;
      end if;
      Pos := Next;

      Encode_VarInt (Max_Value, Out_Buf, Pos, Next, Status);
      if Status /= WT_OK then
         return;
      end if;
      Out_Len := Next - 1;
      Status  := WT_OK;
   end Encode_Limit_Capsule;

end NakedWT_Wire;
