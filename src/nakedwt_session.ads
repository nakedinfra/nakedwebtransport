------------------------------------------------------------------------------
--  NakedWT_Session — Dynamic Chunk_Slab WebTransport Session Supervisor    --
--  License: Apache-2.0 | SPARK_Mode => On | Zero Heap | Auto-Reclaim       --
--                                                                          --
--  API/lifecycle modeled after webtransport4j & draft-ietf-webtrans-http3: --
--    * Session_Connecting -> Session_Ready -> Session_Draining -> Closed   --
--    * Backed by NakedCore.Memory.Chunk_Slab (0 chunks idle, auto-reclaim) --
--    * RFC 9218 stream priority (urgency 0..7 + incremental)               --
--    * Generation-tagged handles prevent UAF & double-close across reuse.  --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

with Interfaces; use Interfaces;
with NakedCore.Memory.Chunk_Slab;

package NakedWT_Session is

   package Slab renames NakedCore.Memory.Chunk_Slab;

   subtype Priority_Urgency is Natural range 0 .. 7;

   type Session_State is
     (Session_None,
      Session_Connecting,
      Session_Ready,
      Session_Draining,
      Session_Closed);

   type Stream_Priority is record
      Urgency     : Priority_Urgency := 3;
      Incremental : Boolean          := False;
   end record;

   type WT_Session_Entry is record
      State             : Session_State   := Session_None;
      Session_Stream_ID : Unsigned_64     := 0;
      Open_Uni_Streams  : Natural         := 0;
      Open_Bidi_Streams : Natural         := 0;
      Max_Uni_Streams   : Natural         := 16;
      Max_Bidi_Streams  : Natural         := 16;
      Datagrams_Rx      : Unsigned_64     := 0;
      Datagrams_Tx      : Unsigned_64     := 0;
      Default_Priority  : Stream_Priority := (others => <>);
      Last_Error_Code   : Unsigned_32     := 0;
   end record;

   type Chunk_Sessions is array (Slab.Local_Index) of WT_Session_Entry;
   type Session_Grid   is array (Slab.Chunk_Index) of Chunk_Sessions;

   type Session_Manager is record
      Alloc    : Slab.Chunk_Slab_Allocator := (others => <>);
      Sessions : Session_Grid              := (others => (others => (others => <>)));
   end record;

   type Manager_Stats is record
      Active_Sessions  : Natural     := 0;
      Allocated_Chunks : Natural     := 0;
      Reclaimed_Chunks : Unsigned_64 := 0;
      Allocated_Bytes  : Unsigned_64 := 0;
   end record;

   procedure Init
     (M         : out Session_Manager;
      Max_RAM_B : Unsigned_64);

   procedure Open_Session
     (M                 : in out Session_Manager;
      Session_Stream_ID : Unsigned_64;
      Owner             : Slab.Owner_ID;
      Handle            : out Slab.Slab_Handle;
      Ok                : out Boolean)
     with Pre => (Session_Stream_ID mod 4) = 0;

   procedure Mark_Ready
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean);

   procedure Begin_Drain
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean);

   procedure Set_Priority
     (M        : in out Session_Manager;
      Handle   : Slab.Slab_Handle;
      Priority : Stream_Priority;
      Ok       : out Boolean);

   procedure Record_Uni_Stream
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean);

   procedure Record_Bidi_Stream
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean);

   procedure Record_Datagram_Rx
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean);

   procedure Close_Session
     (M          : in out Session_Manager;
      Handle     : Slab.Slab_Handle;
      Error_Code : Unsigned_32 := 0;
      Closed     : out Boolean);

   function Get_Stats (M : Session_Manager) return Manager_Stats;

end NakedWT_Session;
