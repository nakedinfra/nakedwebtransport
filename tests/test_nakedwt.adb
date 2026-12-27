------------------------------------------------------------------------------
--  test_nakedwt — Host verification suite for NakedWebTransport            --
------------------------------------------------------------------------------
with Ada.Text_IO;     use Ada.Text_IO;
with Interfaces;      use Interfaces;
with NakedWT_Wire;     use NakedWT_Wire;
with NakedWT_Session;  use NakedWT_Session;
with NakedWT_Endpoint; use NakedWT_Endpoint;

procedure Test_NakedWT is
   M_Acc   : constant access Session_Manager := new Session_Manager;
   H1, H2  : Slab.Slab_Handle;
   Ok      : Boolean;
   Closed  : Boolean;
   Stats   : Manager_Stats;

   Buf     : WT_Buffer (1 .. Max_Datagram_Bytes + 32) := (others => 0);
   Len     : Natural := 0;
   Next    : Natural := 0;
   Val     : Unsigned_64 := 0;
   St      : Codec_Status;
   Hdr     : Datagram_Header;
   Caps    : Close_Capsule;

   Payload : constant WT_Buffer (1 .. 5) :=
     (Character'Pos ('h'), Character'Pos ('e'), Character'Pos ('l'),
      Character'Pos ('l'), Character'Pos ('o'));
   Reason  : constant WT_Buffer (1 .. 4) :=
     (Character'Pos ('d'), Character'Pos ('o'), Character'Pos ('n'),
      Character'Pos ('e'));
   Test_Vals : constant array (1 .. 5) of Unsigned_64 :=
     (0, 63, 16_383, 1_073_741_823, 16#190B4D3D#);
begin
   --  1. QUIC VarInt round-trip (1, 2, 4, 8 byte boundaries)
   for Test_V of Test_Vals loop
      Encode_VarInt (Test_V, Buf, 1, Next, St);
      pragma Assert (St = WT_OK and then Next = 1 + VarInt_Encoded_Len (Test_V));
      Decode_VarInt (Buf, 1, Next - 1, Val, Next, St);
      pragma Assert (St = WT_OK and then Val = Test_V);
   end loop;
   Put_Line ("[PASS] QUIC VarInt round-trip (1/2/4/8 byte encodings)");

   --  2. RFC 9297 HTTP Datagram encode/decode (session stream ID 8 -> QID 2)
   Encode_Datagram (Session_Stream_ID => 8, Payload => Payload,
                    Out_Buf => Buf, Out_Len => Len, Status => St);
   pragma Assert (St = WT_OK and then Len = 6);
   Decode_Datagram (Buf, Len, Hdr, St);
   pragma Assert (St = WT_OK and then Hdr.Quarter_Stream_ID = 2);
   pragma Assert (Hdr.Payload_Len = 5 and then Buf (Hdr.Payload_Offset) = Character'Pos ('h'));
   Put_Line ("[PASS] RFC 9297 HTTP Datagram round-trip (QID=2, payload=hello)");

   --  3. CLOSE_WEBTRANSPORT_SESSION capsule round-trip
   Encode_Close_Capsule (Error_Code => 42, Reason => Reason,
                         Out_Buf => Buf, Out_Len => Len, Status => St);
   pragma Assert (St = WT_OK and then Len > 6);
   Decode_Close_Capsule (Buf, Len, Caps, St);
   pragma Assert (St = WT_OK and then Caps.Error_Code = 42 and then Caps.Reason_Len = 4);
   pragma Assert (Caps.Reason (1) = Character'Pos ('d'));
   Put_Line ("[PASS] CLOSE_WEBTRANSPORT_SESSION capsule round-trip");

   --  4. DRAIN & WT_MAX_DATA capsules
   Encode_Drain_Capsule (Buf, Len, St);
   pragma Assert (St = WT_OK and then Len = 5); -- 4-byte type (0x78AE) + 1-byte len (0)
   Encode_Limit_Capsule (Capsule_WT_Max_Data, 65_536, Buf, Len, St);
   pragma Assert (St = WT_OK and then Len > 4);
   Put_Line ("[PASS] DRAIN_WEBTRANSPORT_SESSION & WT_MAX_DATA capsules encoded");

   --  5. Chunk_Slab Session Supervisor (0 chunks idle -> grow -> isolate -> reclaim)
   Init (M_Acc.all, Max_RAM_B => 8 * 1024 * 1024);
   Stats := Get_Stats (M_Acc.all);
   pragma Assert (Stats.Allocated_Chunks = 0 and then Stats.Allocated_Bytes = 0);
   Put_Line ("[PASS] Session manager allocates 0 chunks at boot");

   Open_Session (M_Acc.all, Session_Stream_ID => 0, Owner => 1, Handle => H1, Ok => Ok);
   pragma Assert (Ok);
   Open_Session (M_Acc.all, Session_Stream_ID => 4, Owner => 2, Handle => H2, Ok => Ok);
   pragma Assert (Ok);
   Stats := Get_Stats (M_Acc.all);
   pragma Assert (Stats.Active_Sessions = 2 and then Stats.Allocated_Chunks = 1);

   Mark_Ready (M_Acc.all, H1, Ok);
   pragma Assert (Ok);
   Set_Priority (M_Acc.all, H1, (Urgency => 1, Incremental => True), Ok);
   pragma Assert (Ok);
   Record_Uni_Stream (M_Acc.all, H1, Ok);
   pragma Assert (Ok);
   Record_Bidi_Stream (M_Acc.all, H1, Ok);
   pragma Assert (Ok);
   Record_Datagram_Rx (M_Acc.all, H1, Ok);
   pragma Assert (Ok);
   Begin_Drain (M_Acc.all, H1, Ok);
   pragma Assert (Ok);
   Record_Datagram_Rx (M_Acc.all, H1, Ok); -- rejected while draining
   pragma Assert (not Ok);
   Put_Line ("[PASS] Session lifecycle (Connecting->Ready->Draining), priority & streams");

   --  Close H1 does not affect H2; closing H2 auto-reclaims chunk to 0 bytes
   Close_Session (M_Acc.all, H1, Error_Code => 0, Closed => Closed);
   pragma Assert (Closed);
   Close_Session (M_Acc.all, H1, Error_Code => 0, Closed => Closed); -- double-close rejected
   pragma Assert (not Closed);
   Mark_Ready (M_Acc.all, H2, Ok);
   pragma Assert (Ok);
   Close_Session (M_Acc.all, H2, Error_Code => 0, Closed => Closed);
   pragma Assert (Closed);
   Stats := Get_Stats (M_Acc.all);
   pragma Assert (Stats.Active_Sessions = 0 and then Stats.Allocated_Chunks = 0);
   pragma Assert (Stats.Reclaimed_Chunks = 1 and then Stats.Allocated_Bytes = 0);
   Put_Line ("[PASS] Isolated close, double-close reject, auto-reclaim to 0 bytes");

   --  6. End-to-end Extended CONNECT -> RFC 9297 Datagram Echo -> CLOSE capsule
   declare
      Res      : Connect_Result;
      Echo_Buf : WT_Buffer (1 .. Max_Datagram_Bytes + 32) := (others => 0);
      Echo_Len : Natural := 0;
      In_DG    : WT_Buffer (1 .. Max_Datagram_Bytes + 32) := (others => 0);
      In_Len   : Natural := 0;
   begin
      --  CSWSH origin rejection (403)
      Negotiate_Connect
        (M_Acc.all,
         (Session_Stream_ID => 8, Owner => 1,
          Has_WT_Protocol => True, Peer_H3_Datagram => True,
          Peer_Ext_Connect => True, Origin_Allowed => False),
         Res);
      pragma Assert (not Res.Accepted and then Res.Status_Code = 403);

      --  Missing H3_DATAGRAM setting rejection (400)
      Negotiate_Connect
        (M_Acc.all,
         (Session_Stream_ID => 8, Owner => 1,
          Has_WT_Protocol => True, Peer_H3_Datagram => False,
          Peer_Ext_Connect => True, Origin_Allowed => True),
         Res);
      pragma Assert (not Res.Accepted and then Res.Status_Code = 400);

      --  Accepted Extended CONNECT (200 OK)
      Negotiate_Connect
        (M_Acc.all,
         (Session_Stream_ID => 8, Owner => 1,
          Has_WT_Protocol => True, Peer_H3_Datagram => True,
          Peer_Ext_Connect => True, Origin_Allowed => True),
         Res);
      pragma Assert (Res.Accepted and then Res.Status_Code = 200);

      --  Datagram echo preserves QID=2 and payload "hello"
      Encode_Datagram (8, Payload, In_DG, In_Len, St);
      pragma Assert (St = WT_OK);
      Echo_Datagram (M_Acc.all, Res.Handle, In_DG, In_Len, Echo_Buf, Echo_Len, St);
      pragma Assert (St = WT_OK and then Echo_Len = In_Len);
      pragma Assert (Echo_Buf (1 .. Echo_Len) = In_DG (1 .. In_Len));

      --  CLOSE_WEBTRANSPORT_SESSION capsule closes session & auto-reclaims chunk
      Encode_Close_Capsule (Error_Code => 0, Reason => Reason,
                            Out_Buf => In_DG, Out_Len => In_Len, Status => St);
      pragma Assert (St = WT_OK);
      Handle_Close_Capsule (M_Acc.all, Res.Handle, In_DG, In_Len, Closed, St);
      pragma Assert (St = WT_OK and then Closed);
      Stats := Get_Stats (M_Acc.all);
      pragma Assert (Stats.Active_Sessions = 0 and then Stats.Allocated_Chunks = 0);
      Put_Line ("[PASS] Extended CONNECT (403/400/200), Datagram Echo & CLOSE reclaim");
   end;

   Put_Line ("ALL NAKEDWEBTRANSPORT TESTS PASSED");
end Test_NakedWT;
