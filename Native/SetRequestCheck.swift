import AppKit
import AVFoundation

extension Booth {
    // No listener, guest transport, playback or user set writes. --isolated
    // additionally exercises the staged folder in the dedicated test root.
    func auditRequestEdit()throws {
        guard CommandLine.arguments.contains("--check"),CommandLine.arguments.contains("--request-edit"),
              !audioInUse,!isBusy,!performingSet,!preparingSet,loading.isEmpty,setRows.isEmpty,requests.queue.isEmpty
        else{throw BuildFailure("Run a fresh muted --check --request-edit")}
        func check(_ condition:Bool,_ label:String)throws {
            if !condition {throw BuildFailure("Request audit • "+label)}
        }
        updateRequestLibrary()
        let hidden=Set(library.filter{hiddenTracks.contains($0.key)}.map{$0.song.record})
        var records=Set<String>()
        let eligible=availableTracks.filter{t in
            guard let a=t.analysis,let file=t.file,(95...145).contains(a.bpm),a.seconds>86,
                  (0...5).contains(a.grid),a.stamp==TrackAnalysis.stamp(file),!hidden.contains(t.song.record)
            else{return false}
            return records.insert(t.song.record).inserted
        }.sorted{abs(($0.analysis?.bpm ?? 0)-120)<abs(($1.analysis?.bpm ?? 0)-120)}
        guard eligible.count>=5,let guest=eligible.first(where:{t in
            RequestedTrack(title:t.title,artist:t.genre).match(requests.library)?.localKey==t.key
        }) else{throw BuildFailure("Need five analyzed local tracks and one unambiguous release")}
        let submitted=RequestedTrack(title:guest.title,artist:guest.genre)
        guard let song=submitted.match(requests.library),requests.add(submitted) else{throw BuildFailure("Missing local request match")}
        let oldHidden=hiddenTracks,oldPlayed=played,oldPanel=showSet,oldAssist=assist,oldFresh=skipPlayed
        let oldPage=setPage,oldProgress=setProgress,oldStatus=setStatus,oldID=currentSetID
        defer {
            if preparingSet {stopBuilding()}
            requests.remove(submitted.id)
            hiddenTracks=oldHidden;played=oldPlayed;showSet=oldPanel;assist=oldAssist;skipPlayed=oldFresh
            setRows=[];setPage=oldPage;setProgress=oldProgress;setStatus=oldStatus;currentSetID=oldID
        }
        assist=true;showSet=true;skipPlayed=true;played=[];setPage=0;currentSetID=nil
        var rows=[SetRow]()
        for track in eligible.filter({$0.key != guest.key}).prefix(4) {
            let a=track.analysis!,bar=240/a.bpm
            var row=SetRow(track:track.withBPM(a.bpm),at:rows.last?.end ?? 0,cue:a.grid+8*bar,grid:a.grid,length:a.seconds)
            row.span=16*bar;rows.append(row)
        }
        for i in 0..<rows.count-1 {
            var row=rows[i]
            row.style=18;row.blendBars=1
            try autoreleasepool{try row.rebuildClip(rows[i+1])}
            rows[i]=row
        }
        setRows=rows
        let isolated=CommandLine.arguments.contains("--isolated")
        if isolated {
            let original=try SavedSet(rows,minutes:setMinutes,genres:setGenres,pace:setPace,party:partyOnly,title:"Request audit")
            try original.write(rows,cancelled:{false})
            currentSetID=original.id;refreshSavedSets()
        }
        let beforeID=currentSetID,beforeFiles=Set(savedSets.map(\.id))
        func command()->SetRequestCommand? {
            setPage=1/tracksPerPage
            let point=NSPoint(x:573,y:libraryTop+130+Double(1%tracksPerPage)*38+17)
            guard let menu=libraryMenu(at:point) else{return nil}
            return menu.items.flatMap{$0.submenu?.items ?? []}.compactMap{$0.representedObject as? SetRequestCommand}.first
        }
        requests.accept(submitted.id)
        try check(command()==nil,"A pin became an approval")
        requests.approve(submitted.id,match:song)
        guard let first=command() else{throw BuildFailure("Missing approved substitution")}
        played.insert(guest.key);try check(command()==nil,"Repeated song offered");played=[]
        hiddenTracks.insert(guest.key);try check(command()==nil,"Hidden song offered");hiddenTracks=oldHidden
        let alias=Track(title:guest.title+" (Radio Edit)",genre:guest.genre,bpm:guest.bpm,file:nil,index:-1)
        setRows[0]=SetRow(track:alias,at:0,cue:0,grid:0,length:90)
        try check(command()==nil,"Another edition of the same song was offered");setRows=rows
        let test=RequestEdit(rows:rows,index:1,track:guest,hints:CueLibrary.shared.hints(guest),words:[])
        do {
            _=try test.rendered(cancelled:{true})
            throw BuildFailure("Cancelled request rendered")
        }catch is CancellationError{}
        try check(test.affected==[0,1],"Wrong handoffs invalidated")
        func run(_ command:SetRequestCommand,revoke:Bool)throws {
            beginRequestEdit(command)
            try check(preparingSet,"Edit did not start")
            if revoke {requests.revoke(submitted.id)}
            let deadline=Date().addingTimeInterval(75)
            while preparingSet && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
            try check(!preparingSet,"Edit timed out")
        }
        try run(first,revoke:true)
        try check(setRows[1].track.key==rows[1].track.key && currentSetID==beforeID && setRows[0].clip===rows[0].clip,
                  "Revoked edit changed the original")
        if isolated {try check(Set(SavedSet.catalog().map(\.id))==beforeFiles,"Revocation left an orphan set")}
        requests.approve(submitted.id,match:song)
        try check((try? requestTrack(first,ticket:setTicket))==nil,"An older approval survived reapproval")
        guard let second=command() else{throw BuildFailure("Missing fresh approval")}
        try run(second,revoke:false)
        let revised=setRows
        try check(revised.count==rows.count && revised[1].track.key==guest.key,"Substitution failed • "+setStatus)
        for i in rows.indices {
            try check(rows[i].at==revised[i].at && rows[i].span==revised[i].span,"Wall clock moved")
            if i != 1 {try check(rows[i].track.key==revised[i].track.key,"Another slot changed")}
            if i<2 {
                try check(revised[i].clip !== rows[i].clip && revised[i].clipFits(revised[i+1]),"Stale handoff")
            }else {try check(revised[i].clip===rows[i].clip,"Unrelated audio changed")}
        }
        if isolated {
            guard let copy=savedSets.first(where:{$0.id==currentSetID}),copy.id != beforeID,
                  let original=savedSets.first(where:{$0.id==beforeID}) else{throw BuildFailure("Copy or original missing")}
            let opened=try copy.read(library,cancelled:{false})
            let kept=try original.read(library,cancelled:{false})
            try check(opened[1].track.key==guest.key && kept[1].track.key==rows[1].track.key,"Wrong saved track")
            for i in [0,1,2] {
                guard let disk=opened[i].clip,let intended=revised[i].clip,disk.frameLength==intended.frameLength,
                      let d=disk.floatChannelData,let r=intended.floatChannelData else{throw BuildFailure("Invalid saved mix")}
                for channel in 0..<2 {
                    try check(memcmp(d[channel],r[channel],Int(disk.frameLength)*MemoryLayout<Float>.size)==0,"Stale audio reused from the original")
                }
            }
        }
        try check(!audioInUse && !requests.active,"Unexpected playback or guest listener")
        print("Request edit passed • pinned vs approved, exact local edition, hidden, fresh, duplicate, cancel, revoke, both handoffs, fixed running time",isolated ? "and saved copy":"")
    }
}
