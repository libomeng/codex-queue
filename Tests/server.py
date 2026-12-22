#!/usr/bin/env python3
import json,sys,os
directory=os.path.dirname(os.path.realpath(__file__))
def send(**data): print(json.dumps(data),flush=True)
def read(key):
    with open(os.path.join(directory,key)) as f: return f.read()
def write(key,val,mode='w'):
    with open(os.path.join(directory,key),mode) as f: f.write(val)
for line in sys.stdin:
    request=json.loads(line)
    if 'id' not in request:continue
    m,p=request['method'],request['params']
    out={}
    mode=read('usage')
    if m=='initialize' and mode=='handshake':
        send(id=request['id'],error={'code':-32601,'message':'unsupported'})
        continue
    if m=='initialize':out={'userAgent':'Codex Desktop/0.177.3 (Mac OS)'}
    if m=='account/read' and mode!='identity':out={'account':None if mode=='logout' else {'type':'apiKey' if mode=='api' else 'chatgpt'}}
    if m=='account/rateLimits/read' and mode=='error':
        send(id=request['id'],error={'code':-32601,'message':'unsupported'})
        continue
    if m=='account/rateLimits/read' and (mode.isdigit() or mode=='catalog'):
        out={'ordinaryUsageAllowed':True,'rateLimits':{'primary':{'usedPercent':int(mode) if mode.isdigit() else 0,'windowDurationMins':300},'secondary':{'usedPercent':24,'windowDurationMins':10080}}}
    if m=='model/list':out={'data':[dict(model='sample',displayName='Sample',supportedReasoningEfforts=[{'reasoningEffort':'high'}])]}
    if m=='model/list' and mode=='catalog':out={'data':None}
    if m in ('thread/start','thread/resume'):
        assert os.path.isdir(p['cwd'])
        assert p['sandbox']=='workspace-write' and p['approvalPolicy']=='never'
        out={'thread':{'id':'00000000-1111-2222-3333-444444444444'}}
    if m=='thread/read':
        out={'thread':{'cwd':directory,'turns':[{'id':'saved','status':'completed','items':[{'type':'agentMessage','text':'recovered'}]}]}}
    if m=='turn/start':
        prompt=p['input'][0]['text']
        write('calls',prompt+'\n','a')
        turn={'id':p['clientUserMessageId'],'status':'inProgress','items':[]}
        args=dict(threadId=p['threadId'],turnId=turn['id'])
        if prompt=='disconnect':sys.exit()
        if prompt=='parent':
            assert p['model']=='sample' and p['effort']=='high'
        send(id=request['id'],result={'turn':turn})
        if prompt=='hold':
            send(method='turn/completed',params={'threadId':p['threadId'],'turn':dict(turn,id='different',status='completed')})
            continue
        if prompt=='acted':send(method='item/started',params=dict(args,item={'type':'commandExecution'}))
        if prompt in ('acted','retry','limited'):
            turn.update(status='failed',error=dict(message='busy',codexErrorInfo='usageLimitExceeded' if prompt=='limited' else 'serverOverloaded'))
        else:
            send(method='item/completed',params=dict(args,item=dict(type='agentMessage',text='OK')))
            turn.update(status='completed')
        send(method='turn/completed',params={'threadId':p['threadId'],'turn':turn})
        continue
    if m=='turn/interrupt':
        send(method='turn/completed',params=dict(threadId=p['threadId'],turn=dict(id=p['turnId'],status='interrupted')))
    send(id=request['id'],result=out)
