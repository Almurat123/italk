#!/usr/bin/env python3
"""Build the fixed, versioned System Bridge. No generated code or arbitrary action input at runtime.
V2 is retained as the tested baseline. Apple action identifiers are checked against the
reviewed public ShortcutKit catalogs (pass their directory as --catalog).
"""
import argparse, copy, json, plistlib, re, uuid
from pathlib import Path

ROOT=Path(__file__).resolve().parent
P='is.workflow.actions.'
parser=argparse.ArgumentParser();parser.add_argument('--catalog',type=Path,required=True);args=parser.parse_args()
builtins=json.loads((args.catalog/'builtin-actions.json').read_text());intents=json.loads((args.catalog/'apple-app-intents.json').read_text())['actions']
base=plistlib.loads((ROOT/'"iTalk System Bridge v2"_unsigned.shortcut').read_bytes())
A=copy.deepcopy(base['WFWorkflowActions'][:8]);ops=[];ids={a.get('WFWorkflowActionParameters',{}).get('UUID') for a in A};actionRef={'Type':'ActionOutput','OutputName':'actionName','OutputUUID':A[7]['WFWorkflowActionParameters']['UUID']}

def uid():return str(uuid.uuid4()).upper()
def ref(r):return {'Value':r,'WFSerializationType':'WFTextTokenAttachment'}
def token(*parts):
    s=''; refs={}
    for p in parts:
        if isinstance(p,dict):refs['{%d, 1}'%(len(s.encode('utf-16-le'))//2)]=p;s+='\ufffc'
        else:s+=p
    return {'Value':{'string':s,'attachmentsByRange':refs},'WFSerializationType':'WFTextTokenString'} if refs else s

def act(id,params=None,out=None):
    if not id.startswith(('com.','is.')):id=P+id
    p=dict(params or {})
    if id in intents and intents[id].get('appIntentIdentifier'):
        a=intents[id];app=a['app'];p['AppIntentDescriptor']={'AppIntentIdentifier':a['appIntentIdentifier'],'BundleIdentifier':app['bundleIdentifier'],'Name':app['name'],'TeamIdentifier':app.get('teamId') or '0000000000'}
    if id not in builtins and id not in intents:raise ValueError('unverified action '+id)
    if out:
        u=uid();p.update(UUID=u,CustomOutputName=out);ids.add(u)
    A.append({'WFWorkflowActionIdentifier':id,'WFWorkflowActionParameters':p})
    return {'Type':'ActionOutput','OutputName':out,'OutputUUID':u} if out else None

def field(k):return act('gettext',{'WFTextActionText':token({'Type':'Variable','VariableName':'request','Aggrandizements':[{'Type':'WFDictionaryValueVariableAggrandizement','DictionaryKey':k}]})},'field_'+k)
def cond(r,condition=4,**params):
    group=uid();act('conditional',{'GroupingIdentifier':group,'WFCondition':condition,'WFControlFlowMode':0,'WFInput':{'Type':'Variable','Variable':ref(r)},**params});return group
def end(g):act('nothing');act('conditional',{'GroupingIdentifier':g,'WFControlFlowMode':2,'UUID':uid()});act('nothing')
def stop(v):act('output',{'WFOutput':v})
def guard(r,message='missing value'):
    g=cond(r,101);stop('error: '+message);end(g)
def date(k):
    r=field(k);guard(r,'missing date');return act('date',{'WFDateActionMode':'Specified Date','WFDateActionDate':token(r)},'date_'+k)
def text(r):return act('detect.text',{'WFInput':ref(r)},'resultText')
def ack(action,r=None,require=False):
    if r is not None:
        if require:guard(r,'no entity returned; inspect native app before retry')
        stop(token('italk-v3|'+action+'|',text(r)))
    else:stop('italk-v3|'+action+'|action-completed')
def confirm(*parts):act('alert',{'WFAlertActionCancelButtonShown':True,'WFAlertActionTitle':'iTalk System Bridge','WFAlertActionMessage':token(*parts)})
def choose(r,prompt):
    guard(r,'no matching item');c=act('choosefromlist',{'WFInput':ref(r),'WFChooseFromListActionPrompt':prompt,'WFChooseFromListActionSelectMultiple':False,'WFChooseFromListActionSelectAll':False},'selectedEntity');guard(c,'no selection');return c

def filter_(id,property=None,query=None,limit=20,extra=None):
    p={'WFContentItemLimitEnabled':True,'WFContentItemLimitNumber':limit}
    if property:
        p['WFContentItemFilter']={'Value':{'WFActionParameterFilterPrefix':1,'WFContentPredicateBoundedDate':False,'WFActionParameterFilterTemplates':[{'Property':property,'Operator':99,'Removable':True,'Values':{'String':token(query)}}]},'WFSerializationType':'WFContentPredicateTableTemplate'}
    p.update(extra or {});return act(id,p,'matchedItems')

def param(k,kind,description,required=True,**kw):return dict(name=k,kind=kind,description=description,required=required,**kw)
def op(name,action,desc,cap,permission,params,body,data='general',result='receipt'):
    g=cond(actionRef,WFConditionalActionString=action);body(action);end(g)
    ops.append(dict(name=name,action=action,description=desc,capability=cap,permission=permission,parameters=params,dataClass=data,result=result))
S=lambda k,d,lim=200,required=True:param(k,'string',d,required,maxLength=lim)
E=lambda k,d,vs:param(k,'string',d,enumValues=vs)
N=lambda k,d,lo,hi,kind='integer':param(k,kind,d,minimum=lo,maximum=hi)
B=lambda k,d:param(k,'boolean',d)
read='readOnly';write='lowRiskAction';ask='confirmBeforeAction';personal='personal'
# Reuse the actual V2 timer and alarm creation validation paths. The V2 binary is never overwritten.
for i,a in enumerate(copy.deepcopy(base['WFWorkflowActions'][8:62])):
    def walk(x):
        if isinstance(x,dict):
            for k,v in list(x.items()):
                if isinstance(v,str):
                    if v=='italk-system-bridge-v2':x[k]='italk-system-bridge-v3'
                    elif v.startswith('italk-timer-started-v2:'):x[k]=v.replace('italk-timer-started-v2:','italk-timer-started-v3:')
                else:walk(v)
        elif isinstance(x,list):
            for v in x:walk(v)
    walk(a)
    if i in (27,50):
        # exact indices of V2 alarm.list and alarm.create outputs, relative to 8
        old=a['WFWorkflowActionParameters']['WFOutput'];v=old['Value'];prefix='italk-v3|'+('alarm.list' if i==27 else 'alarm.create')+'|';shift=len(prefix.encode('utf-16-le'))//2
        v['string']=prefix+v['string'];v['attachmentsByRange']={"{%d, %s}"%(int(k.split(',')[0][1:])+shift,k.split(',')[1].strip()[:-1]):r for k,r in v['attachmentsByRange'].items()}
    A.append(a)
ops.append(dict(name='alarm_set',action='alarm.create',description='在原生时钟创建下一次 HH:mm 一次性闹钟，用户核对，返回创建结果与列表',capability='alarms',permission=ask,parameters=[S('time','HH:mm',5),S('label','名称',80)],dataClass=personal,result='text'))
ops.append(dict(name='alarm_list',action='alarm.list',description='读取苹果时钟真实闹钟列表',capability='alarms',permission=read,parameters=[],dataClass=personal,result='text'))
for name,action,intent,desc in [('timer_status','timer.status','GetCurrentTimerDetailsIntent','读取当前原生计时器剩余时间'),('timer_pause','timer.pause','PauseTimerIntent','暂停当前原生计时器'),('timer_resume','timer.resume','ResumeTimerIntent','恢复当前原生计时器'),('timer_cancel','timer.cancel','CancelTimerIntent','取消当前原生计时器')]:
    def body(a,intent=intent,reading=name=='timer_status'):
        if reading:r=act('com.apple.clock.'+intent,{'mode':'remainingTime'},'timerRemaining');ack(a,r)
        else:act('com.apple.clock.'+intent);ack(a)
    op(name,action,desc,'alarms',read if name=='timer_status' else ask if name=='timer_cancel' else write,[],body,result='text' if name=='timer_status' else 'receipt')
for verb,intent in [('start','Start'),('stop','Stop'),('lap','Lap'),('reset','Reset')]:
    def body(a,intent=intent):act('com.apple.clock.'+intent+'StopwatchIntent');ack(a)
    op('stopwatch_'+verb,'stopwatch.'+verb,'苹果时钟秒表 '+verb,'alarms',ask if verb=='reset' else write,[],body)
for verb in ['enable','disable','delete']:
    def body(a,verb=verb):
        r=act('com.apple.mobiletimer-framework.MobileTimerIntents.MTGetAlarmsIntent',out='alarms');c=choose(r,'请选择要操作的原生闹钟');t=text(c);confirm('确认 '+verb+'：',t)
        if verb=='delete':act('com.apple.clock.DeleteAlarmIntent',{'entities':ref(c)})
        else:act('com.apple.mobiletimer-framework.MobileTimerIntents.MTToggleAlarmIntent',{'operation':'turn','state':verb=='enable','alarm':ref(c),'ShowWhenRun':True})
        ack(a,act('com.apple.mobiletimer-framework.MobileTimerIntents.MTGetAlarmsIntent',out='alarmsAfter'))
    op('alarm_'+verb,'alarm.'+verb,'从系统列表选择并确认 '+verb+' 闹钟','alarms',ask,[],body,personal,'text')
# Notes: exact selected entity for writes; never treat a title string as an entity or delete a whole match set.
def note_create(a):
    title=field('title');body=field('body');guard(title);guard(body);confirm('创建备忘录：',title)
    r=act('com.apple.mobilenotes.SharingExtension',{'name':token(title),'contents':token(body),'OpenWhenRun':False},'createdNote');ack(a,r,True)
op('notes_create','notes.create','创建 Apple 备忘录', 'documents',ask,[S('title','标题'),S('body','正文',4000)],note_create,personal,'text')
def note_find(a):
    q=field('query');guard(q);ack(a,filter_('filter.notes','Name',q))
op('notes_find','notes.find','按名称查找 Apple 备忘录（最多 20 项）','documents',read,[S('query','名称关键词',80)],note_find,personal,'text')
for verb in ['append','delete']:
    def body(a,verb=verb):
        q=field('query');guard(q);r=filter_('filter.notes','Name',q);c=choose(r,'请选择准确的备忘录');t=text(c);confirm('确认 '+verb+'：',t)
        if verb=='append':
            b=field('body');guard(b);ack(a,act('appendnote',{'operation':'append','entity':ref(c),'text':token(b)},'updatedNote'),True)
        else:act('com.apple.Notes.DeleteNotesLinkAction',{'entities':ref(c)});ack(a)
    op('notes_'+verb,'notes.'+verb,'选择实际备忘录后 '+verb,'documents',ask,[S('query','名称关键词',80)]+([S('body','追加内容',4000)] if verb=='append' else []),body,personal,'text' if verb=='append' else 'receipt')
# Native app operations with explicit, scoped preview schemas; keep richer legacy APIs until parity is verified.
def cal_create(a):
    t=field('title');guard(t);s=date('start');e=date('end');loc=field('location');n=field('notes');confirm('添加日历日程：',t)
    r=act('addnewevent',{'WFCalendarItemTitle':token(t),'WFCalendarItemStartDate':token(s),'WFCalendarItemEndDate':token(e),'WFCalendarItemLocation':token(loc),'WFCalendarItemNotes':token(n),'ShowWhenRun':True},'newEvent');ack(a,r,True)
op('bridge_calendar_create','calendar.create','快捷指令打开原生日程确认并返回创建对象（V3）','calendar',ask,[S('title','标题'),S('start','带时区 ISO-8601',40),S('end','带时区 ISO-8601',40),S('location','地点',200,False),S('notes','备注',1000,False)],cal_create,personal,'text')
def cal_list(a):
    r=act('getupcomingevents',{'WFGetUpcomingItemCount':20,'WFDateSpecifier':'Any Day'},'upcomingEvents');ack(a,r)
op('bridge_calendar_upcoming','calendar.upcoming','读取未来最多 20 个 Apple 日历日程','calendar',read,[],cal_list,personal,'text')
def rem_create(a):
    t=field('title');guard(t);d=field('due');n=field('notes');confirm('添加提醒事项：',t)
    g=cond(d,101);r=act('addnewreminder',{'WFCalendarItemTitle':token(t),'WFCalendarItemNotes':token(n),'WFAlertEnabled':'No Alert'},'newReminder');ack(a,r,True);end(g)
    dt=date('due');r=act('addnewreminder',{'WFCalendarItemTitle':token(t),'WFCalendarItemNotes':token(n),'WFAlertEnabled':'Alert','WFAlertCondition':'At Time','WFAlertCustomTime':token(dt)},'newReminder');ack(a,r,True)
op('bridge_reminder_create','reminder.create','创建 Apple 提醒事项，明确日期时创建系统提醒','reminders',ask,[S('title','标题'),S('due','带时区 ISO-8601',40,False),S('notes','备注',1000,False)],rem_create,personal,'text')
for name,action,id,prop,cap in [('bridge_calendar_find','calendar.find','filter.calendarevents','Title','calendar'),('bridge_reminder_find','reminder.find','filter.reminders','Title','reminders'),('bridge_contacts_find','contacts.find','filter.contacts','Name','contacts'),('bridge_music_find','music.find','filter.music','Title','media')]:
    def body(a,id=id,prop=prop):q=field('query');guard(q);ack(a,filter_(id,prop,q))
    op(name,action,'在对应苹果 App 按标题或名称查找（最多 20 项）',cap,read,[S('query','关键词',80)],body,personal,'text')
for action,id,prop,cap,delete in [('calendar.delete','filter.calendarevents','Title','calendar','removeevents'),('reminder.delete','filter.reminders','Title','reminders','removereminders')]:
    def body(a,id=id,prop=prop,delete=delete):
        q=field('query');guard(q);c=choose(filter_(id,prop,q),'请选择要删除的记录');t=text(c);confirm('确认删除：',t)
        # Apple's classic removal actions consume WFInput; selected entity only.
        act(delete,{'WFInputEvents' if delete=='removeevents' else 'WFInputReminders':ref(c),**({'WFCalendarIncludeFutureEvents':False} if delete=='removeevents' else {})});ack(a)
    op('bridge_'+action.replace('.','_'),action,'选择实际记录并确认删除',cap,ask,[S('query','名称关键词',80)],body,personal)
for done in (True,False):
    def body(a,done=done):
        q=field('query');guard(q);c=choose(filter_('filter.reminders','Title',q),'请选择提醒事项');confirm('确认改变完成状态：',text(c));r=act('setters.reminders',{'Mode':'Set','WFContentItemPropertyName':'Is Completed','WFReminderContentItemIsCompleted':done,'WFInput':ref(c)},'updatedReminder');ack(a,r,True)
    op('bridge_reminder_'+('complete' if done else 'restore'),'reminder.'+('complete' if done else 'restore'),'选择提醒事项并改变完成状态','reminders',ask,[S('query','名称关键词',80)],body,personal,'text')
def contact_create(a):
    given=field('givenName');guard(given);family=field('familyName');phone=field('phone');email=field('email');org=field('organization');confirm('新建联系人：',family,given)
    r=act('addnewcontact',{'WFContactFirstName':token(given),'WFContactLastName':token(family),'WFContactPhoneNumbers':token(phone),'WFContactEmails':token(email),'WFContactCompany':token(org),'ShowWhenRun':True},'newContact');ack(a,r,True)
op('bridge_contacts_create','contacts.create','通过 Shortcuts 打开原生联系人确认','contacts',ask,[S('givenName','名',40),S('familyName','姓',40,False),S('phone','电话',30,False),S('email','邮箱',80,False),S('organization','单位',80,False)],contact_create,personal,'text')
# Music native actions, no invented playback state. Query by title with user selecting exact tracks.
for verb,identifier,params in [('pause','pausemusic',{'WFPlayPauseBehavior':'Pause'}),('play','pausemusic',{'WFPlayPauseBehavior':'Play'}),('next','skipforward',{}),('previous','skipback',{'WFSkipBackBehavior':'Previous Song'}),('restart','seek',{'WFSeekBehavior':'To Time','WFTimeInterval':{'Value':{'Magnitude':'0','Unit':'sec'},'WFSerializationType':'WFQuantityFieldValue'}})]:
    def body(a,id=identifier,params=params):act(id,params);ack(a)
    op('bridge_music_'+('resume' if verb=='play' else verb),'music.'+('resume' if verb=='play' else verb),'苹果音乐 '+verb,'media',write,[],body)
def now_playing(a):ack(a,act('getcurrentsong',out='currentSong'))
op('bridge_music_now_playing','music.now_playing','读取当前歌曲（不推断播放或暂停状态）','media',read,[],now_playing,personal,'text')
def music_play(a):
    q=field('query');guard(q);c=choose(filter_('filter.music','Title',q),'请选择要播放的歌曲');act('playmusic',{'WFMediaItems':ref(c)});ack(a,act('getcurrentsong',out='currentSong'))
op('bridge_music_play','music.play','按歌名查找并选择原生音乐曲目','media',write,[S('query','歌名关键词',80)],music_play,personal,'text')
# Device settings are explicit set operations, never blind toggles. No system changes on import or ping.
for label,identifier,cap in [('wifi','wifi.set','network'),('bluetooth','bluetooth.set','bluetooth'),('cellular','cellulardata.set','network'),('airplane','airplanemode.set','device'),('low_power','lowpowermode.set','device'),('orientation_lock','orientationlock.set','device'),('night_shift','nightshift.set','device'),('true_tone','truetone.set','device')]:
    for enabled in (True,False):
        state='on' if enabled else 'off'
        def body(a,id=identifier,enabled=enabled):act(id,{'operation':'set','OnValue':enabled});ack(a)
        op('settings_'+label+'_'+state,'settings.'+label+'.'+state,'设置系统 '+label+' '+state,cap,ask,[],body)
for style in ['dark','light']:
    def body(a,style=style):act('appearance',{'operation':'set','style':style});ack(a,act('getdevicedetails',{'WFDeviceDetail':'Current Appearance'},'appearance'))
    op('settings_appearance_'+style,'settings.appearance.'+style,'设置系统深色或浅色模式','device',write,[],body,result='text')
def vol(a):
    r=field('level');guard(r);v=act('number',{'WFNumberActionNumber':ref(r)},'volume');act('setvolume',{'WFVolume':ref(v)});ack(a,act('getdevicedetails',{'WFDeviceDetail':'Current Volume'},'volumeAfter'))
op('settings_volume','settings.volume','设置系统媒体音量 0–1','device',ask,[N('level','媒体音量',0,1,'number')],vol,result='text')
def focus(a):ack(a,act('dnd.getfocus',out='currentFocus'))
op('settings_focus_status','settings.focus.status','读取当前系统专注模式','device',read,[],focus,result='text')
# Low-risk photo metadata/album creation only. Actual image bytes stay in the existing native local path.
def photos_album(a):
    t=field('title');guard(t);confirm('创建相册：',t);ack(a,act('com.apple.Photos.CreateAlbumIntent',{'title':token(t),'OpenWhenRun':False},'createdAlbum'),True)
op('photos_create_album','photos.album.create','创建苹果照片中的相册','photos',ask,[S('title','相册名',80)],photos_album,personal,'text')
# Explicit user-selected targets for edit operations. No implicit identity guessing.
for name,action,id,prop,cap,key,setter in [('bridge_calendar_rename','calendar.rename','filter.calendarevents','Title','calendar','WFCalendarEventContentItemTitle','setters.calendarevents'),('bridge_reminder_rename','reminder.rename','filter.reminders','Title','reminders','WFReminderContentItemTitle','setters.reminders')]:
    def body(a,id=id,prop=prop,key=key,setter=setter):
        q=field('query');guard(q);t=field('title');guard(t);c=choose(filter_(id,prop,q),'请选择要修改的记录');confirm('修改为：',t);r=act(setter,{'Mode':'Set','WFContentItemPropertyName':'Title',key:token(t),'WFInput':ref(c)},'updatedItem');ack(a,r,True)
    op(name,action,'选择实际记录后修改标题',cap,ask,[S('query','查找关键词',80),S('title','新标题',200)],body,personal,'text')
# A compose action is not evidence that a message was sent. Keep native multi-recipient compose parity until verified.
def sms(a):
    to=field('recipient');b=field('body');guard(to);guard(b);confirm('打开短信编辑界面，收件人：',to);ph=act('phonenumber',{'WFPhoneNumber':token(to)},'recipient');act('sendmessage',{'ShowWhenRun':True,'WFSendMessageActionRecipients':ref(ph),'WFSendMessageContent':token(b)});ack(a)
op('bridge_message_compose','message.compose','打开短信编辑界面（单号码、用户确认发送，不代表已发送）','communication',ask,[S('recipient','完整手机号码',40),S('body','短信正文',1000)],sms,personal)
def mail(a):
    to=field('recipient');subject=field('subject');b=field('body');guard(to);confirm('打开邮件编辑界面，收件人：',to);em=act('email',{'WFEmailAddress':token(to)},'recipient');act('sendemail',{'WFSendEmailActionToRecipients':ref(em),'WFSendEmailActionSubject':token(subject),'WFSendEmailActionInputAttachments':token(b),'WFSendEmailActionShowComposeSheet':True,'WFSendEmailActionSaveAsDraft':True});ack(a)
op('bridge_mail_draft','mail.draft','打开单收件人邮件草稿（不自动发送）','communication',ask,[S('recipient','完整邮箱',120),S('subject','主题',200),S('body','正文',4000)],mail,personal)
# Health raw samples: bounded, sensitive, no sum or made-up zero, never replace the exact HealthKit aggregate with this result.
for slug,label in [('steps','Steps'),('sleep','Sleep'),('distance','Walking + Running Distance'),('energy','Active Calories'),('exercise','Exercise Minutes')]:
    def body(a,label=label):
        f={'Value':{'WFActionParameterFilterPrefix':1,'WFContentPredicateBoundedDate':False,'WFActionParameterFilterTemplates':[{'Bounded':True,'Operator':4,'Property':'Type','Removable':False,'Values':{'Enumeration':{'Value':label,'WFSerializationType':'WFStringSubstitutableState'}}},{'Bounded':True,'Operator':1002,'Property':'Start Date','Removable':False,'Values':{'Number':'7','Unit':16}}]},'WFSerializationType':'WFContentPredicateTableTemplate'}
        r=act('filter.health.quantity',{'WFContentItemFilter':f,'WFContentItemLimitEnabled':True,'WFContentItemLimitNumber':20},'healthSamples');ack(a,r)
    op('bridge_health_today_'+slug,'health.today.'+slug,'读取今天最多 20 条 '+label+' 原始健康样本（非总计）','health',read,[],body,'sensitive','text')
for kind,ident in [('photos','getlastphoto'),('screenshots','getlastscreenshot'),('videos','getlastvideo')]:
    def body(a,ident=ident):
        p={'WFGetLatestPhotoCount':10}
        if ident=='getlastphoto':p['WFGetLatestPhotosActionIncludeScreenshots']=True
        r=act(ident,p,'recentItems');ack(a,r)
    op('bridge_recent_'+kind,'photos.recent.'+kind,'读取最近十项照片或视频的文本表示（不返回图像文件）','photos',read,[],body,personal,'text')
# Focus mode uses the observed built-in DND identifier rather than a model-supplied toggle.
for state in [True,False]:
    def body(a,state=state):
        fm={'Value':{'WFDictionaryFieldValueItems':[{'WFKey':{'Value':{'string':k},'WFSerializationType':'WFTextTokenString'},'WFValue':{'Value':{'string':v},'WFSerializationType':'WFTextTokenString'}} for k,v in [('DisplayString','Do Not Disturb'),('Identifier','com.apple.donotdisturb.mode.default')]]},'WFSerializationType':'WFDictionaryFieldValue'}
        act('dnd.set',{'Operation':'Turn','Enabled':state,'AssertionType':'Turned Off','FocusModes':fm});ack(a,act('dnd.getfocus',out='currentFocus'))
    op('settings_dnd_'+('on' if state else 'off'),'settings.dnd.'+('on' if state else 'off'),'打开或关闭系统勿扰模式','device',ask,[],body,result='text')
stop('error: unsupported action')
# Static invariants: every reference resolves; no network/shell/script action; all selectors are single item.
allids={a.get('WFWorkflowActionParameters',{}).get('UUID') for a in A};assert len({o['name'] for o in ops})==len(ops)
def verify(x):
    if isinstance(x,dict):
        if x.get('Type')=='ActionOutput':assert x.get('OutputUUID') in allids, x
        for v in x.values():verify(v)
    elif isinstance(x,list):
        for v in x:verify(v)
for a in A:
    verify(a);assert a['WFWorkflowActionIdentifier'] not in {P+'downloadurl',P+'runshellscript',P+'runworkflow',P+'notification'}
    if a['WFWorkflowActionIdentifier']==P+'choosefromlist':assert a['WFWorkflowActionParameters']['WFChooseFromListActionSelectMultiple'] is False
base['WFWorkflowActions']=A;base['WFWorkflowName']='iTalk System Bridge v3';base['WFWorkflowTypes']=[]
(ROOT/'iTalk System Bridge v3.unsigned.shortcut').write_bytes(plistlib.dumps(base,fmt=plistlib.FMT_BINARY,sort_keys=False))
(ROOT/'system-bridge-v3-manifest.json').write_text(json.dumps({'version':3,'operations':[{**o,'parameters':{p['name']:{k:v for k,v in p.items() if k!='name'} for p in o['parameters']}} for o in ops]},ensure_ascii=False,indent=2)+'\n')
print('V3:',len(ops),'operation definitions + ping + timer.start;',len(A),'workflow actions')
