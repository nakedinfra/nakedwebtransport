------------------------------------------------------------------------------
--  NakedWT_Endpoint — WebTransport Extended CONNECT & Echo Router          --
--  License: Apache-2.0 | SPARK_Mode => On | Zero Heap                      --
--                                                                          --
--  Connects HTTP/3 Extended CONNECT (:protocol = webtransport), RFC 9297   --
--  datagrams, and draft-ietf-webtrans-http3 capsules directly to the       --
--  Chunk_Slab session supervisor (modeled after webtransport4j handlers).  --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;
with NakedWT_Wire;    use NakedWT_Wire;
with NakedWT_Session; use NakedWT_Session;

package NakedWT_Endpoint is

   type Connect_Request is record
      Session_Stream_ID : Unsigned_64 := 0;
      Owner             : Slab.Owner_ID := 1;
      Has_WT_Protocol   : Boolean     := False;
      Peer_H3_Datagram  : Boolean     := False;
      Peer_Ext_Connect  : Boolean     := False;
      Origin_Allowed    : Boolean     := False;
   end record;

   type Connect_Result is record
      Status_Code : Natural          := 400;
      Accepted    : Boolean          := False;
      Handle      : Slab.Slab_Handle := Slab.Null_Handle;
   end record;

   --  Validate RFC 9220 Extended CONNECT (:protocol = webtransport) + origin
   --  policy + H3_DATAGRAM setting, open a Chunk_Slab session, and mark Ready.
   procedure Negotiate_Connect
     (M      : in out Session_Manager;
      Req    : Connect_Request;
      Result : out Connect_Result)
     with Pre => (Req.Session_Stream_ID mod 4) = 0;

   --  Decode incoming RFC 9297 HTTP Datagram, validate live session state,
   --  record RX metric, and build echoed HTTP Datagram into Out_Buf.
   procedure Echo_Datagram
     (M       : in out Session_Manager;
      Handle  : Slab.Slab_Handle;
      In_Buf  : WT_Buffer;
      In_Len  : Natural;
      Out_Buf : out WT_Buffer;
      Out_Len : out Natural;
      Status  : out Codec_Status)
     with Pre => In_Buf'First = 1
                 and then In_Len <= In_Buf'Length
                 and then In_Buf'Last <= Natural'Last - 8
                 and then Out_Buf'First = 1
                 and then Out_Buf'Length >= Max_Datagram_Bytes + 8
                 and then Out_Buf'Last <= Natural'Last - 16;

   --  Handle an incoming CLOSE_WEBTRANSPORT_SESSION capsule on the CONNECT
   --  stream: isolates and closes only that session, reclaiming empty chunks.
   procedure Handle_Close_Capsule
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      In_Buf : WT_Buffer;
      In_Len : Natural;
      Closed : out Boolean;
      Status : out Codec_Status)
     with Pre => In_Buf'First = 1
                 and then In_Len <= In_Buf'Length
                 and then In_Buf'Last <= Natural'Last - 8;

end NakedWT_Endpoint;
