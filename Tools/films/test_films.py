"""Private-media-free regression checks for the projection pipeline."""
import unittest
import array
import hashlib
import tempfile
from pathlib import Path
from unittest import mock

import attach
import gesture_paths
import audition
import backing
import sequence
import levels
import panels
import panorama
import plistlib
import prepare
import reels
import samples
import shot_data
import typeprint
import json
from align import fingerprint
from program import plan
from provenance import verified

import numpy as np
from scipy import signal

from align import measure, confirm, quiet_edges, RATE
from spectral import recover, features
from verify import inspect
from prepare import encode
from exposure_check import measure as exposure, WIDTH, HEIGHT, check_detail, DETAIL
from samples import score_window, playable_wall, phrase_score, parse_clocks, authored_start
from provenance import category, signature


def soundtrack(seed):
    rng=np.random.default_rng(seed)
    # Independent carriers with a nonrepeating envelope in each band.
    seconds=96
    t=np.arange(seconds*RATE)/RATE
    mix=np.zeros_like(t)
    for frequency in range(70,950,85):
        envelope=np.interp(t,np.arange(0,seconds+.2,.1),rng.uniform(-1.,1.,seconds*10+2))
        phase=frequency*t+4*np.sin(t*.73+frequency)
        mix+=np.cos(2*np.pi*phase)*np.maximum(0.,envelope)
    return (.19*mix+.006*rng.normal(size=len(t))).astype(np.float32)


class Sync(unittest.TestCase):
    def test_quiet_edges_prove_each_slice_on_the_same_clock(self):
        rng=np.random.default_rng(843)
        x=rng.normal(0,.003,45*RATE).astype('f')
        x[RATE*7:RATE*31]*=35
        film=np.pad(x,(RATE,0))
        original=[[6.,31.5,1.,1.]]
        self.assertEqual(quiet_edges(x,film,original,45),[[0.,45.,1.,1.]])
        film[(1+36)*RATE:(1+39)*RATE]=0
        result=quiet_edges(x,film,original,45)
        self.assertEqual(result,[[0.,36.,1.,1.]])
        self.assertEqual(original,[[6.,31.5,1.,1.]])
        x[:6*RATE]=0
        self.assertEqual(quiet_edges(x,film,original,45)[0][0],6)
        x[:6*RATE]=.04*np.sin(2*np.pi*230*np.arange(6*RATE)/RATE)
        film[RATE:7*RATE]=x[:6*RATE]
        self.assertEqual(quiet_edges(x,film,original,45)[0][0],6)

    def test_edge_cannot_slide_to_a_repeated_chorus(self):
        x=np.random.default_rng(12).normal(0,.01,30*RATE).astype('f')
        y=np.roll(x,RATE//2)
        self.assertEqual(quiet_edges(x,y,[[3.,24.,1.,0.]],30),[[3.,24.,1.,0.]])
        self.assertEqual(quiet_edges(x,x,[[3.,24.,.96,0.]],30),[[3.,24.,.96,0.]])

    @classmethod
    def setUpClass(cls):
        cls.record=soundtrack(970)
        cls.other=soundtrack(353)

    def test_album_omission_and_intro(self):
        s=self.record
        film=np.concatenate((np.zeros(2*RATE),s[:41*RATE],s[49*RATE:])).astype('f')
        spans,coverage,_,issue=measure(s,film,96)
        self.assertFalse(issue)
        self.assertGreater(coverage,.79)
        self.assertLess(coverage,.99)
        self.assertAlmostEqual(spans[0][3],2,delta=.02)
        self.assertAlmostEqual(spans[-1][3],-6,delta=.02)
        self.assertTrue(inspect(features(s),features(film),spans)['passed'])

    def test_trim_unsupported_applause_at_both_ends(self):
        def hit(x,y,t,r,d):
            if t<3 or 27<=t<35 or t>=58:return None
            return (t,1,.75)
        proof=[[0,30,1,7],[32,60,1,14],[68,75,1,20]]
        with mock.patch.object(backing,'residual',side_effect=hit):
            self.assertEqual(backing.witnessed_edges(None,None,proof),
                             [[3,27,1,7],[35,58.5,1,14]])
        self.assertEqual(proof[0][0],0)

    def test_dense_second_check_refuses_sparse_match(self):
        first=[[0,96,1,0]]
        clipped=[[3,93,1,0]]
        accepted=((clipped,.9375,.84,''),'chronological',{})
        with mock.patch.object(backing,'matches',return_value=[]), \
             mock.patch.object(backing,'chain',return_value=first), \
             mock.patch.object(backing,'qualify',side_effect=[None,accepted]), \
             mock.patch.object(backing,'witnessed_edges',return_value=clipped), \
             mock.patch.object(backing,'residual',return_value=(0,90,.7)):
            self.assertIsNone(backing.recover(None,None,96,96))

    def test_choose_chorus_in_order(self):
        s=self.record
        first=s[:24*RATE]
        song=np.concatenate((first,s[24*RATE:54*RATE],first,s[54*RATE:]))
        # An extra intro in the film and one short instrumental cut.
        movie=np.concatenate((np.zeros(4*RATE),song[:35*RATE],song[47*RATE:]))
        decision=backing.recover(features(song),features(movie),120,112)
        self.assertIsNotNone(decision)
        (spans,coverage,_,_),method,stats=decision
        self.assertEqual(method,'chronological')
        self.assertEqual(spans,sequence.forward(spans))
        self.assertTrue(stats['passed'])
        self.assertGreater(coverage,.8)
        self.assertAlmostEqual(spans[0][3],4.,delta=.03)
        self.assertAlmostEqual(spans[-1][3],-8.,delta=.03)
        self.assertIsNone(backing.recover(features(s),features(self.other),96,96))

    def test_repeated_hook_alone_is_not_a_match(self):
        hook=self.record[:12*RATE]
        a=np.concatenate((hook,self.record[12*RATE:]))
        b=np.concatenate((hook,self.other[12*RATE:]))
        self.assertIsNone(backing.recover(features(a),features(b),96,96))

    def test_projection_is_a_subset_of_the_proof(self):
        proof=[[0,20,1,1],[20,23,1,80],[23,46,1,1],[46,70,1,-2]]
        cut={'spans':proof}
        sequence.set_screen(cut)
        self.assertEqual(cut['spans'],proof)
        self.assertEqual(sequence.screen(cut),[proof[0],proof[2],[49,70,1,-2]])
        self.assertEqual(sequence.forward(sequence.screen(cut)),sequence.screen(cut))
        self.assertEqual(sequence.forward([[0,6,1,60],[6,79,1,0]]),[[6,79,1,0]])
        cut['spans']=[[0,120,1.,0.]]
        sequence.set_screen(cut)
        self.assertNotIn('screenSpans',cut)
        self.assertEqual(category('a1234567890','Song (Live 2012 from Paris)'),'Live performance')

    def test_broadcast_speed(self):
        film=signal.resample_poly(self.record,24,25)
        spans,coverage,_,issue=measure(self.record,film,96)
        self.assertFalse(issue)
        self.assertGreater(coverage,.9)
        self.assertAlmostEqual(spans[0][2],.96,delta=.001)
        self.assertTrue(inspect(features(self.record),features(film),spans)['passed'])

    def test_nonlinear_master(self):
        film=np.tanh(self.record*4.2)
        film=np.concatenate((np.zeros(3*RATE,dtype='f'),-film))
        recovered=recover(self.record,film,96)
        self.assertIsNotNone(recovered)
        self.assertAlmostEqual(recovered[0][0][3],3,delta=.04)
        self.assertTrue(inspect(features(self.record),features(film),recovered[0])['passed'])

    def test_reject_unrelated(self):
        decision,_,stats=confirm(self.record,self.other,96)
        self.assertTrue(decision[3])
        self.assertIsNone(stats)
        self.assertIsNone(recover(self.record,self.other,96))
        x=features(self.record)
        self.assertFalse(inspect(x,x,[[0,93,1,.29]])['passed'])

    def test_stamp(self):
        cut=dict(fileKey='a',audioTime=12,videoID='z',videoTime=13,spans=[[1,25,1,2]])
        self.assertNotEqual(signature(cut),signature(dict(cut,spans=[[1,25,1,1.75]])))


class Print(unittest.TestCase):
    def test_print_needs_distributed_changes_on_stroke_edges(self):
        width=176
        blank=bytes(width*92)
        page=bytearray(blank)
        for y in range(36,50):
            for x in range(32,144,8):page[y*width+x]=230
        self.assertEqual(prepare.moving_letters(bytes(page)*100),0)
        self.assertEqual(prepare.moving_letters((blank+bytes([255])*len(blank))*50),0)
        self.assertLess(prepare.moving_letters(bytes(page)*5+blank*115),.2)
        self.assertGreater(prepare.moving_letters((bytes(page)*5+blank*5)*12),.9)
        self.assertFalse(prepare.publisher_lyrics('not-a-video',{'id':'../bad'}))

    def test_spherical_camera_uses_the_same_positions_after_seek(self):
        for take in panorama.TAKES:
            self.assertEqual(panorama.pose(take[0][0]),take[0][1:])
            for (start,*_), (end,*_) in zip(take,take[1:]):
                self.assertGreater(end,start)
                for at in np.arange(start,end-.045,.1):
                    yaw,pitch,fov=panorama.pose(at)
                    self.assertTrue(-40<pitch<40 and 45<fov<127)
                    self.assertLess(abs(yaw-panorama.pose(at+1/24)[0]),.58)
        self.assertTrue(130<panorama.pose(70)[0]<145)

    def test_partial_camera_pass_resumes_only_the_exact_projection(self):
        with tempfile.TemporaryDirectory() as base:
            folder=Path(base)
            note=folder/'print.json'
            stamp=hashlib.sha256(b"example print").digest()
            name='LCL_'+panorama.base64.urlsafe_b64encode(stamp).decode()[:7]
            clip=folder/(name+'.mp4')
            clip.write_bytes(b"example print")
            note.write_text(json.dumps(dict(identity=['one'],stamp=stamp.hex(),prefix=name)))
            self.assertEqual(panorama.existing_print(folder,note,['one']),clip)
            self.assertIsNone(panorama.existing_print(folder,note,['two']))
            clip.write_bytes(b"changed")
            self.assertIsNone(panorama.existing_print(folder,note,['one']))

    def test_sheet_must_belong_to_the_exact_rehearsal(self):
        with tempfile.TemporaryDirectory() as temp:
            folder=Path(temp)
            key='3'*64
            path=folder/'shots'/(key+'.plist')
            path.parent.mkdir()
            entry=dict(fileKey=key,source='local',edition=3345,duration=60.)
            frames=[dict(time=n*6,jpeg=b'\xff\xd8'+b'a'*14) for n in range(8)]
            def write():
                path.write_bytes(plistlib.dumps(dict(entry,frames=frames),fmt=plistlib.FMT_BINARY))
            write()
            self.assertTrue(shot_data.current(folder,entry))
            for altered in [dict(edition=3346),dict(source='LED'),dict(fileKey='../invalid'),dict(duration=30)]:
                self.assertFalse(shot_data.current(folder,{**entry,**altered}))
            frames[-1]['time']=5
            write()
            self.assertFalse(shot_data.current(folder,entry))
            path.write_bytes(b'broken'*90)
            self.assertFalse(shot_data.current(folder,entry))

    @staticmethod
    def encode(change, light=lambda i:.3,**meta):
        frames=[[[i,change(i)]] for i in range(420)]
        lights=[[i/25,.5,.5,light(i),.3,light(i),.02,.98] for i in range(len(frames))]
        return encode(dict(frames=frames,lights=lights),dict(width=1280,height=720,fps=25,length=len(frames)/25,**meta))

    def test_concert_matte(self):
        _,stats=self.encode(lambda i:8,matteInset=.123)
        self.assertEqual(stats['crop'],.123)
        with self.assertRaises(ValueError):self.encode(lambda i:8,matteInset=.9)

    def test_static_cover_and_tracking(self):
        self.assertTrue(self.encode(lambda i:50 if i==1 else 0)[1]['cameraIssue'])
        data,stats=self.encode(lambda i:5 if i%3==0 else 1)
        self.assertEqual(len(data),420*80)
        self.assertFalse(stats['cameraIssue'])
        self.assertEqual(stats['shots'],1)

    def test_moving_lights_on_dark_ground(self):
        colors=lambda i:.75 if (i//29)%2 else .2
        self.assertTrue(self.encode(lambda i:0,colors)[1]['cameraIssue'])
        self.assertFalse(self.encode(lambda i:4 if i%11==0 else 0,colors)[1]['cameraIssue'])

    def test_detect_washout_and_holds(self):
        frames=lambda levels:(bytes([x])*(WIDTH*HEIGHT) for x in levels)
        self.assertTrue(exposure(frames(range(50,140)))['passed'])
        self.assertFalse(exposure(frames([250]*30))['passed'])
        self.assertFalse(exposure(frames([0]*30))['passed'])
        self.assertFalse(exposure(frames([80]*60))['passed'])

    def test_slow_beams(self):
        def beam(i):
            x=10+i//6
            return bytes(42 if j%WIDTH==x else 2 for j in range(WIDTH*HEIGHT))
        self.assertTrue(exposure(beam(i) for i in range(90))['passed'])
        self.assertFalse(exposure(beam(1) for i in range(90))['passed'])
        self.assertFalse(exposure(bytes([15 if j==0 else 0 for j in range(WIDTH*HEIGHT)])
                                  for i in range(30))['passed'])

    def test_detail_review_never_excuses_a_freeze_or_bad_exposure(self):
        coarse=lambda level:exposure([bytes([level])*(WIDTH*HEIGHT)]*72)
        beam=lambda n:bytes(75 if i%8==n%8 else 25 for i in range(DETAIL))
        frames=[beam(i) for i in range(12)]
        self.assertTrue(check_detail(coarse(31),frames)['passed'])
        self.assertFalse(check_detail(coarse(31),frames[:2])['passed'])
        self.assertFalse(check_detail(coarse(31),frames[:4]+[frames[3]]*8)['passed'])
        self.assertFalse(check_detail(coarse(31),[bytes([30+i%4])*DETAIL for i in range(12)])['passed'])
        for level in [0,250]:
            self.assertFalse(check_detail(coarse(level),frames)['passed'])

    def test_respect_breaks_and_retake(self):
        raw=array.array('f',[0.]*20*25*82)
        for i in range(25*82):
            raw[i*20+10]=.3
            raw[i*20+16]=i/25
            raw[i*20+19]=int(i/70)
        cut=dict(spans=[[0,82,1,0]],interludes=[[17,33,0]])
        first=score_window(cut,[],raw,82,12,.5)
        self.assertTrue(first+12<=17 or first>=33)
        second=score_window(cut,[],raw,82,12,.5,[first])
        self.assertGreaterEqual(abs(first-second),9.6)

    def test_source_disclosure(self):
        self.assertEqual(category('example','Artist (Visualizer)'),'Artist visualizer')
        self.assertEqual(category('example',"Artist at Radio 1's Big Weekend"),'Live performance')
        self.assertEqual(category('example',"Paper Planes (Official) Live Video"),'Live performance')

    def test_prefer_the_sung_phrase_and_keep_the_camera(self):
        raw=array.array('f',[0.]*20*25*82)
        for i in range(25*82):
            raw[i*20+10]=.3
            raw[i*20+16]=i/25
            raw[i*20+19]=int(i/70)
        windows=[(48,51),(52,58)]
        self.assertEqual(phrase_score(20,12,windows),0)
        self.assertEqual(phrase_score(48,12,windows),1)
        self.assertAlmostEqual(phrase_score(54,12,windows),4/7.8)
        take=score_window(dict(spans=[[0,82,1,0]]),[],raw,82,12,.5,windows=windows)
        self.assertGreater(phrase_score(take,12,windows),.7)
        take=score_window(dict(spans=[[0,44,1,0],[60,82,1,0]]),[],raw,82,12,.5,windows=windows)
        self.assertEqual(phrase_score(take,12,windows),0)
        self.assertEqual(category('example','One Dance (Live On SNL)'),'Live performance')
        self.assertEqual(category('LCL_1234567','Title'),'Local video')


class GestureFrames(unittest.TestCase):
    @staticmethod
    def take(cut_after=1000,pan=False,low=False):
        rows=[]
        for i in range(17):
            delta=i*.009 if pan else 0.
            x=.685 if pan else .685+i*.006
            data=[0.]*33
            for j,u,v in [(0,.5,.28),(1,.5,.41),(2,.57,.41),(3,.43,.41),
                          (4,.67,.44),(6,x,.32 if pan else .32-.005*i)]:
                data[3*j:3*j+3]=[u+delta,v,.17 if low and j==6 else .89]
            rows.append([[i*.125,i//cut_after,0],data])
        return dict(width=960,height=540,points=rows)

    def test_only_a_continuous_moving_arm_can_draw(self):
        self.assertEqual(len(gesture_paths.select(self.take())),1)
        self.assertFalse(gesture_paths.select(self.take(cut_after=4)))
        self.assertFalse(gesture_paths.select(self.take(pan=True)))
        self.assertFalse(gesture_paths.select(self.take(low=True)))

    def test_the_exact_source_owns_its_drawing(self):
        with tempfile.TemporaryDirectory() as d:
            store=Path(d)
            movie=store/'test'
            movie.write_bytes(b'signature only')
            data=self.take()
            data['signature']=[movie.stat().st_size,movie.stat().st_mtime_ns//1_000_000]
            gesture_paths.publish(store,'unit',data,1)
            self.assertEqual(gesture_paths.events(store,'unit',movie)[0],[(0,2)])
            self.assertEqual(gesture_paths.events(store,'../unit',movie),([],None))
            movie.write_bytes(b'new edition')
            self.assertEqual(gesture_paths.events(store,'unit',movie),([],None))
            (store/'unit.bin').write_bytes(b'truncated')
            self.assertEqual(gesture_paths.events(store,'unit',movie),([],None))

    def test_authored_gestures_follow_the_album_clock(self):
        for key,at,movie in [('dakiti',12,12.256625),('holi',81,87.124*.96),
                             ('holi',185.28,(171.404+.995)*.96),('tunak',222,222-44.271-.00012)]:
            spans=gesture_paths.authored_spans(key,310)
            a,b,s,o=next(p for p in spans if p[0]<=at<p[1])
            self.assertAlmostEqual(s*at+o,movie)
        spans=gesture_paths.authored_spans('tunak',310)
        self.assertFalse(gesture_paths.album_intervals(spans,[(170.5,171.9)]))
        self.assertEqual(gesture_paths.authored_spans('other',300),[])

    def test_the_preview_uses_only_reachable_shots(self):
        spans=[[0,10,1,2],[15,80,1.05,4]]
        times=gesture_paths.album_intervals(spans,[(13,15),(56.5,58.6)])
        self.assertEqual(len(times),1)
        self.assertAlmostEqual(times[0][0],50.)
        self.assertAlmostEqual(times[0][1],52.)
        raw=[0.]*(20*2100)
        for i in range(2100):
            raw[i*20+10]=.25;raw[i*20+16]=i/25;raw[i*20+19]=i//71
        at=score_window(dict(spans=spans),[],raw,80,12,.5,gestures=times)
        self.assertTrue(at<50 and at+12>52)


class Glass(unittest.TestCase):
    def test_busy_lighting_pass_does_not_block_import(self):
        with tempfile.TemporaryDirectory() as base, mock.patch.object(panels,'root',Path(base)), \
             mock.patch.object(panels.fcntl,'flock',side_effect=BlockingIOError), \
             mock.patch.object(panels,'prepare') as render, mock.patch('builtins.print'):
            self.assertFalse(panels.for_import('local',Path(base)/'source',{}))
            render.assert_not_called()

    def test_spatial_signal_symmetric_after_seek(self):
        grid=np.zeros((24,8,16,3),'u1')
        grid[3:15,:,2,0]=180
        grid[4:20,:,13,2]=255
        film=panels.develop(grid)
        np.testing.assert_array_equal(film,panels.develop(grid[::-1])[::-1])
        self.assertTrue(np.all(film[10,:,2,0]>100))
        self.assertTrue(np.all(film[10,:,13,2]>100))
        self.assertFalse(film[:,:,5:8].any())
        self.assertFalse(film[:,:,:,1].any())
        with self.assertRaises(ValueError):panels.develop(grid[:2])

    def test_soften_one_frame_and_validate_cache(self):
        grid=np.zeros((11,8,16,3),'u1')
        grid[5]=255
        output=panels.develop(grid)
        exposure=output[:,0,0,0]
        self.assertTrue(0<exposure[3]<exposure[4]<exposure[5]<210)
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'lamps.bin'
            raw=panels.HEADER.pack(panels.MAGIC,600,11,420)+output.tobytes()
            path.write_bytes(raw)
            self.assertTrue(panels.valid(path,600,420))
            self.assertFalse(panels.valid(path,601,420))
            self.assertFalse(panels.valid(path,600,400))
            for bad in (raw[:3],raw[:-1],b'0000'+raw[4:]):
                path.write_bytes(bad)
                self.assertFalse(panels.valid(path,600,420))


class Attachment(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.base=Path(self.tmp.name)
        for folder in ('align','checks','inbox','camera'):
            (self.base/folder).mkdir()
        self.audio=self.base/'local.wav'
        self.audio.write_bytes(b'local song')
        self.name='LCL_abcdefg'
        self.file=self.base/'inbox'/(self.name+'.mp4')
        self.file.write_bytes(b'private footage')
        (self.base/'camera'/(self.name+'.bin')).write_bytes(bytes(80*3000))
        key=hashlib.sha256(str(self.audio).encode()).hexdigest()
        token=hashlib.sha256(b'sample').hexdigest()[:24]
        self.fresh=dict(index=11,file=str(self.audio),sha=key,token=token,record='sample',duration=100.,custom=False)
        self.item=attach.recording(self.base,key,self.fresh)
        self.meta=dict(fingerprint(self.item,self.name,self.file),key=token,fileKey=key,
                       coverage=.9,quality=.86,length=110.,duration=100.,spans=[[5.,95.,1.,5.]])
        self.info=dict(frameCount=3000,shots=11,focused=100,moving=.4,cameraVersion=2,cameraIssue='',
                       videoBytes=self.meta['videoBytes'],videoTime=self.meta['videoTime'])
        self.check=dict(passed=True)

    def put(self):
        attach.install(self.base,self.item,self.meta,self.check,self.info)

    def test_local_commit_and_duplicate(self):
        self.put()
        cut=attach.read(self.base/'catalog.json',[])[0]
        self.assertTrue(verified(self.base,cut))
        self.assertEqual(cut['sourceKind'],'Local video')
        with self.assertRaises(attach.Rejected):self.put()
        with self.assertRaises(attach.Rejected):attach.recording(self.base,self.item['sha'])
        self.assertEqual(len(attach.read(self.base/'tracks.json',[])),1)

    def test_no_publication_on_missing_motion_or_bad_match(self):
        self.check['passed']=False
        with self.assertRaises(attach.Rejected):self.put()
        self.check['passed']=True
        self.info['cameraIssue']='still'
        with self.assertRaises(attach.Rejected):self.put()
        self.info['cameraIssue']=''
        self.audio.write_bytes(b'different longer file')
        with self.assertRaises(attach.Rejected):self.put()
        self.assertFalse((self.base/'catalog.json').exists())

    def test_prior_choices_preserved_on_failed_publication(self):
        old={'11':'existing'}
        attach.save(self.base/'plan.json',old)
        original=attach.save
        def fail(path,value):
            if path.name=='catalog.json':raise OSError('test')
            original(path,value)
        with mock.patch.object(attach,'save',fail):
            with self.assertRaises(OSError):self.put()
        self.assertEqual(attach.read(self.base/'plan.json',{}),old)
        self.assertFalse((self.base/'override.json').exists())
        self.assertFalse((self.base/'tracks.json').exists())

    def test_gaps_with_no_analysis(self):
        cam=self.base/'camera'/(self.name+'.bin')
        self.meta['spans']=[[5,15,1,0],[25,98,1,0]]
        windows=plan(self.item,self.meta,cam)
        self.assertEqual(windows,[[0,5.45,1],[14.55,25.45,1],[97.55,100,1]])
        self.assertEqual(category('source','Performance LIVE @ AOL Sessions'),'Live performance')
        self.assertEqual(category('source','Song (Lyric Video)'),'Lyric video')


class AuditionLevels(unittest.TestCase):
    def test_reject_added_text_from_an_older_renderer(self):
        with tempfile.TemporaryDirectory() as base:
            folder=Path(base)
            key='a'*64
            with mock.patch.object(audition,'root',folder),mock.patch.object(audition,'idle'), \
                 mock.patch.object(audition.subprocess,'Popen') as run:
                renderer=run.return_value.__enter__.return_value
                renderer.stdout=['Clip '+key+' captions 18\n']
                with self.assertRaisesRegex(audition.Unavailable,'added lyrics'):
                    audition.stage(folder,dict(fileKey=key,frames=48),'dual',False,folder/'file.mp4',6)
                flags=run.call_args.args[0]
                self.assertIn('--no-ink',flags)
                self.assertIn('--dual',flags)
                self.assertEqual(flags[flags.index('--wall-program')+1],'6')

    def test_new_print_preserves_prior_link(self):
        with tempfile.TemporaryDirectory() as d:
            directory=Path(d)
            row=dict(sha='a'*64,title='Side / B',artist='One',file='song')
            original=directory/samples.filename(row)
            original.write_bytes(b'earlier print')
            job=dict(frames=48,start=20)
            def emit(source,destination,*args):
                self.assertNotEqual(source,destination)
                destination.write_bytes(b'recut')
                return {}
            with mock.patch.object(samples,'previews',directory),mock.patch.object(samples,'soundtrack',emit):
                samples.combine(row,job,original,reprint=True)
            self.assertEqual(original.read_bytes(),b'earlier print')
            self.assertEqual((directory/samples.filename(row,job)).read_bytes(),b'recut')
            with self.assertRaises(ValueError):samples.filename(row,{'printID':'../mix'})
    def test_user_excerpt_is_frame_aligned_and_bounded_by_song(self):
        self.assertEqual(audition.interval(165.18,70,20),(70,480))
        self.assertEqual(audition.interval(165.18,150,45),(150,364))
        self.assertEqual(audition.interval(165.18,20,0),(0,3964))
        for args in [(float('nan'),0,20),(90,90,20),(70,69,90),(70,-1,20),
                     (70,float('inf'),20),(1900,0,0),(130,15,40)]:
            with self.assertRaises(audition.Unavailable):audition.interval(*args)

    def test_preview_failure_restores_the_clip_queue(self):
        from argparse import Namespace
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)
            song=path/'track';song.write_bytes(b'rehearsal')
            key=hashlib.sha256(str(song).encode()).hexdigest()
            queue=path/'tracks.json'
            queue.write_text(json.dumps([dict(sha=key,file=str(song),duration=100)]))
            (path/'gallery.json').write_text(json.dumps([dict(fileKey=key,source='LED')]))
            ready=path/'clips.json';ready.write_text('[{"prior":1}]')
            args=Namespace(key=key,mode='dual',app=path,start=0,seconds=20,no_ink=False,wall_program=0)
            with mock.patch.multiple(audition,root=path,home=path,renders=path,queue=queue), \
                 mock.patch.object(audition,'stage',side_effect=audition.Unavailable('cancel')) as stage:
                with self.assertRaisesRegex(audition.Unavailable,'LED wall'):audition.make(args)
                stage.assert_not_called()
                args.mode='led'
                with self.assertRaisesRegex(audition.Unavailable,'cancel'):audition.make(args)
                self.assertEqual(json.loads(ready.read_text()),[{'prior':1}])

    def test_negative_switches_and_silent_sections(self):
        frames=np.repeat(np.array([[0],[254],[0],[255]],np.uint8),64,axis=1)
        self.assertEqual(typeprint.changes(frames)['changes40'],3)
        self.assertEqual(typeprint.changes(np.zeros_like(frames))['changes40'],0)
        weights=typeprint.envelopes(np.zeros(2400),32)
        self.assertEqual(weights.shape,(32,2))
        self.assertTrue(np.isfinite(weights).all())
        self.assertEqual(float(weights.max()),0)

    def test_r128_summary_and_constant_gain(self):
        reading=levels.parse('I: -11.9 LUFS\nTrue peak:\n  Peak: 0.8 dBFS')
        self.assertAlmostEqual(levels.trim(reading),-4.1)
        self.assertTrue(levels.needs_trim(reading))
        self.assertFalse(levels.needs_trim(dict(lufs=-16.8,dbtp=-4.)))
        self.assertFalse(levels.needs_trim(dict(lufs=-19.,dbtp=-1.5)))
        with self.assertRaises(ValueError):levels.parse('I: -70.0 LUFS\nPeak: -inf dBFS')
        with self.assertRaises(ValueError):levels.parse('I: -23.9 LUFS')

    def test_headroom_and_quiet_masters(self):
        self.assertAlmostEqual(levels.trim(dict(lufs=-22.,dbtp=-1.2)),-.7)
        quiet=dict(lufs=-25.,dbtp=-12.)
        self.assertEqual(levels.trim(quiet),6.)
        self.assertEqual(levels.trim(quiet,dict(lufs=-16.,dbtp=-5.)),6.)
        self.assertEqual(levels.trim(quiet,quiet),9.)

    def test_clip_is_only_replaced_after_encoded_peak_and_timing_check(self):
        with tempfile.TemporaryDirectory() as directory:
            movie=Path(directory)/'clip.mp4'
            movie.write_bytes(b'original')
            def encode(args,**_):
                self.assertEqual(args[args.index('-c:v')+1],'copy')
                self.assertEqual(Path(args[args.index('-i')+1]),movie)
                Path(args[-1]).write_bytes(b'new sound')
            hot=dict(lufs=-10.,dbtp=.3)
            safe=dict(lufs=-16.6,dbtp=-2.)
            streams=[dict(codec_name='h264',nb_frames=288,duration=12),
                     dict(codec_name='aac',duration=12)]
            with mock.patch.object(levels,'pause_for_playback'), \
                 mock.patch.object(levels.subprocess,'run',side_effect=encode) as encoder, \
                 mock.patch.object(levels.subprocess,'check_output',return_value=json.dumps(dict(streams=streams))), \
                 mock.patch.object(levels,'measure',side_effect=[hot,hot,safe,hot,safe]) as meter:
                with self.assertRaises(ValueError):
                    levels.soundtrack(movie,movie,12,frames=289)
                self.assertEqual(movie.read_bytes(),b'original')
                self.assertEqual(meter.call_count,3)
                self.assertEqual(encoder.call_count,2)
                levels.soundtrack(movie,movie,12,frames=288)
                self.assertEqual(movie.read_bytes(),b'new sound')
                with self.assertRaises(ValueError):
                    levels.soundtrack(movie,movie,12,audio=movie)


class Reels(unittest.TestCase):
    def test_authored_alternates_change_the_shot(self):
        for folder,seconds in [('balam',289),('tunak',303),('dakiti-cut',205)]:
            recent=[]
            for _ in range(6):
                at=authored_start(folder,seconds,12,recent)
                self.assertTrue(all(abs(at-old)>=9.6 for old in recent))
                self.assertLessEqual(at+12,seconds)
                recent.append(at)
            self.assertEqual(authored_start(folder,seconds,12,recent),recent[0])

    def test_only_revise_clips_with_changed_projector_lines(self):
        a,b,c='a'*64,'b'*64,'c'*64
        first=f'Unrelated output\nCaption clock {a} {b}\nCaption clock {c} {a}'
        second=first.replace(f'{a} {b}',f'{a} {c}')
        before,after=parse_clocks(first),parse_clocks(second)
        self.assertEqual([k for k in before if before[k]!=after[k]],[a])
        with self.assertRaises(ValueError):parse_clocks(first+'\n'+second)
        with self.assertRaises(ValueError):parse_clocks('No records')

    def test_light_upgrade_keeps_only_matching_audio(self):
        old=[1,'LED',1000,12345.0,1,12]
        new=[1,'LED',1000,12345.0,2,12]
        self.assertTrue(playable_wall(old,new))
        self.assertTrue(playable_wall(new,new))
        glass=[1,'LED',1000,12345.0,3,12]
        self.assertTrue(playable_wall(new,glass))
        self.assertFalse(playable_wall(glass,new))
        for index,value in enumerate([0,'film',1001,12346.0,3,10]):
            stale=old.copy()
            stale[index]=value
            self.assertFalse(playable_wall(stale,new))
        self.assertFalse(playable_wall([],new))

    def setUp(self):
        folder=tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        base=Path(folder.name)
        self.path=base/'Previews'/'Example.mp4'
        self.path.parent.mkdir()
        self.path.write_bytes(b'local placeholder')
        self.index=base/'.build'/'films'/'mixes.json'
        for name,value in [('home',base),('root',self.index.parent)]:
            patch=mock.patch.object(reels,name,value)
            patch.start()
            self.addCleanup(patch.stop)
        self.row=dict(file=self.path.name,title='A to B',kind='Two screens',detail='Lamp test')

    @staticmethod
    def streams(audio='12.0'):
        return json.dumps(dict(streams=[dict(codec_type='video',duration='12'),
                                        dict(codec_type='audio',duration=audio)])).encode()

    def test_revise_in_place(self):
        with mock.patch.object(reels.subprocess,'check_output',return_value=self.streams()):
            self.assertEqual(reels.register([self.row]),1)
            self.assertEqual(reels.register([dict(self.row,title='Correction')]),1)
        item=json.loads(self.index.read_text())[0]
        self.assertEqual(item['title'],'Correction')
        self.assertEqual(item['fileKey'],hashlib.sha256(b'mix|Example.mp4').hexdigest())
        self.assertEqual(item['length'],12)
        before=self.index.read_bytes()
        with mock.patch.object(reels.subprocess,'check_output',return_value=self.streams('19')):
            with self.assertRaises(ValueError):reels.register([self.row])
        self.assertEqual(before,self.index.read_bytes())

    def test_local_files_only(self):
        self.path.with_name('link.mp4').symlink_to(self.path)
        with mock.patch.object(reels.subprocess,'check_output') as probe:
            for name in ['../Example.mp4','link.mp4','missing.mp4','https://example.org/audio.mp4']:
                with self.assertRaises(ValueError):reels.register([dict(self.row,file=name)])
            probe.assert_not_called()

if __name__=='__main__':unittest.main()
