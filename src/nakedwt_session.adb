------------------------------------------------------------------------------
--  NakedWT_Session — Implementation                                        --
------------------------------------------------------------------------------
pragma SPARK_Mode (On);

package body NakedWT_Session is

   procedure Clear_Entry (E : out WT_Session_Entry) is
   begin
      E := (others => <>);
   end Clear_Entry;

   procedure Init
     (M         : out Session_Manager;
      Max_RAM_B : Unsigned_64)
   is
   begin
      for C in Slab.Chunk_Index loop
         for L in Slab.Local_Index loop
            Clear_Entry (M.Sessions (C) (L));
         end loop;
      end loop;
      Slab.Init_Slab
        (A          => M.Alloc,
         Slot_Bytes => 128,
         Max_RAM_B  => Max_RAM_B);
   end Init;

   procedure Open_Session
     (M                 : in out Session_Manager;
      Session_Stream_ID : Unsigned_64;
      Owner             : Slab.Owner_ID;
      Handle            : out Slab.Slab_Handle;
      Ok                : out Boolean)
   is
   begin
      Handle := Slab.Null_Handle;
      Ok     := False;
      if not M.Alloc.Initialized or else not Slab.Slab_Well_Formed (M.Alloc) then
         return;
      end if;

      Slab.Alloc_Slot (M.Alloc, Owner, Handle, Ok);
      if not Ok then
         return;
      end if;

      Clear_Entry (M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx));
      M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).State := Session_Connecting;
      M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).Session_Stream_ID :=
        Session_Stream_ID;
   end Open_Session;

   procedure Mark_Ready
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean)
   is
   begin
      Ok := False;
      if not Slab.Is_Valid_Handle (M.Alloc, Handle) then
         return;
      end if;
      if M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).State = Session_Connecting then
         M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).State := Session_Ready;
         Ok := True;
      end if;
   end Mark_Ready;

   procedure Begin_Drain
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean)
   is
   begin
      Ok := False;
      if not Slab.Is_Valid_Handle (M.Alloc, Handle) then
         return;
      end if;
      if M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).State = Session_Ready then
         M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).State := Session_Draining;
         Ok := True;
      end if;
   end Begin_Drain;

   procedure Set_Priority
     (M        : in out Session_Manager;
      Handle   : Slab.Slab_Handle;
      Priority : Stream_Priority;
      Ok       : out Boolean)
   is
   begin
      Ok := False;
      if not Slab.Is_Valid_Handle (M.Alloc, Handle) then
         return;
      end if;
      M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).Default_Priority := Priority;
      Ok := True;
   end Set_Priority;

   procedure Record_Uni_Stream
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean)
   is
   begin
      Ok := False;
      if not Slab.Is_Valid_Handle (M.Alloc, Handle) then
         return;
      end if;
      declare
         E : WT_Session_Entry renames M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx);
      begin
         if E.State = Session_Ready and then E.Open_Uni_Streams < E.Max_Uni_Streams then
            E.Open_Uni_Streams := E.Open_Uni_Streams + 1;
            Ok := True;
         end if;
      end;
   end Record_Uni_Stream;

   procedure Record_Bidi_Stream
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean)
   is
   begin
      Ok := False;
      if not Slab.Is_Valid_Handle (M.Alloc, Handle) then
         return;
      end if;
      declare
         E : WT_Session_Entry renames M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx);
      begin
         if E.State = Session_Ready and then E.Open_Bidi_Streams < E.Max_Bidi_Streams then
            E.Open_Bidi_Streams := E.Open_Bidi_Streams + 1;
            Ok := True;
         end if;
      end;
   end Record_Bidi_Stream;

   procedure Record_Datagram_Rx
     (M      : in out Session_Manager;
      Handle : Slab.Slab_Handle;
      Ok     : out Boolean)
   is
   begin
      Ok := False;
      if not Slab.Is_Valid_Handle (M.Alloc, Handle) then
         return;
      end if;
      declare
         E : WT_Session_Entry renames M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx);
      begin
         if E.State = Session_Ready and then E.Datagrams_Rx < Unsigned_64'Last then
            E.Datagrams_Rx := E.Datagrams_Rx + 1;
            Ok := True;
         end if;
      end;
   end Record_Datagram_Rx;

   procedure Close_Session
     (M          : in out Session_Manager;
      Handle     : Slab.Slab_Handle;
      Error_Code : Unsigned_32 := 0;
      Closed     : out Boolean)
   is
   begin
      Closed := False;
      if not M.Alloc.Initialized or else not Slab.Slab_Well_Formed (M.Alloc) then
         return;
      end if;
      if Slab.Is_Valid_Handle (M.Alloc, Handle) then
         M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).Last_Error_Code := Error_Code;
         M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx).State := Session_Closed;
         Clear_Entry (M.Sessions (Handle.Chunk_Idx) (Handle.Local_Idx));
      end if;
      Slab.Free_Slot (M.Alloc, Handle, Closed);
   end Close_Session;

   function Get_Stats (M : Session_Manager) return Manager_Stats is
   begin
      return
        (Active_Sessions  => M.Alloc.Active_Slots,
         Allocated_Chunks => M.Alloc.Alloc_Chunks,
         Reclaimed_Chunks => M.Alloc.Reclaimed,
         Allocated_Bytes  => Slab.Allocated_Bytes (M.Alloc));
   end Get_Stats;

end NakedWT_Session;
