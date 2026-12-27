------------------------------------------------------------------------------
--  NakedWT_Endpoint — Implementation                                       --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package body NakedWT_Endpoint is

   procedure Negotiate_Connect
     (M      : in out Session_Manager;
      Req    : Connect_Request;
      Result : out Connect_Result)
   is
      Ok : Boolean := False;
   begin
      Result := (Status_Code => 400, Accepted => False, Handle => Slab.Null_Handle);

      if not Req.Has_WT_Protocol
        or else not Req.Peer_H3_Datagram
        or else not Req.Peer_Ext_Connect
      then
         Result.Status_Code := 400;
         return;
      end if;

      if not Req.Origin_Allowed then
         Result.Status_Code := 403;
         return;
      end if;

      Open_Session (M, Req.Session_Stream_ID, Req.Owner, Result.Handle, Ok);
      if not Ok then
         Result.Status_Code := 503;
         return;
      end if;

      Mark_Ready (M, Result.Handle, Ok);
      if not Ok then
         Result.Status_Code := 500;
         return;
      end if;

      Result.Status_Code := 200;
      Result.Accepted    := True;
   end Negotiate_Connect;

   procedure Echo_Datagram
     (M       : in out Session_Manager;
      Handle  : Slab.Slab_Handle;
      In_Buf  : WT_Buffer;
      In_Len  : Natural;
      Out_Buf : out WT_Buffer;
      Out_Len : out Natural;
      Status  : out Codec_Status)
   is
      Hdr : Datagram_Header;
      Ok  : Boolean := False;
   begin
      Out_Buf := (others => 0);
      Out_Len := 0;

      Decode_Datagram (In_Buf, In_Len, Hdr, Status);
      if Status /= WT_OK then
         return;
      end if;

      if Hdr.Payload_Len > Max_Datagram_Bytes
        or else Hdr.Quarter_Stream_ID > Max_VarInt / 4
      then
         Status := WT_Invalid;
         return;
      end if;

      Record_Datagram_Rx (M, Handle, Ok);
      if not Ok then
         Status := WT_Invalid;
         return;
      end if;

      if Hdr.Payload_Len = 0 then
         declare
            Empty : constant WT_Buffer (1 .. 0) := (others => 0);
         begin
            Encode_Datagram (Hdr.Quarter_Stream_ID * 4, Empty, Out_Buf, Out_Len, Status);
         end;
      elsif Hdr.Payload_Offset >= 1
        and then Hdr.Payload_Offset <= In_Buf'Last
        and then Hdr.Payload_Len - 1 <= In_Buf'Last - Hdr.Payload_Offset
      then
         declare
            P_First : constant Positive := Hdr.Payload_Offset;
            P_Last  : constant Positive := Hdr.Payload_Offset + (Hdr.Payload_Len - 1);
         begin
            Encode_Datagram
              (Session_Stream_ID => Hdr.Quarter_Stream_ID * 4,
               Payload           => In_Buf (P_First .. P_Last),
               Out_Buf           => Out_Buf,
               Out_Len           => Out_Len,
               Status            => Status);
         end;
      else
         Status := WT_Truncated;
      end if;
   end Echo_Datagram;

   procedure Handle_Close_Capsule
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      In_Buf : WT_Buffer;
      In_Len : Natural;
      Closed : out Boolean;
      Status : out Codec_Status)
   is
      Caps : Close_Capsule;
   begin
      Closed := False;
      Decode_Close_Capsule (In_Buf, In_Len, Caps, Status);
      if Status /= WT_OK then
         return;
      end if;
      Close_Session (M, Handle, Caps.Error_Code, Closed);
   end Handle_Close_Capsule;

end NakedWT_Endpoint;
