#!/usr/bin/env python3
"""Freeze independently generated, synthetic cross-app workflows for offline qualification."""
import json
import random
from pathlib import Path

rng = random.Random(20261220)
probes = []
sentinel = 'Original fixture document. Keep unchanged.'

def check(app, field, expected, contains=False):
    return dict(app=app, field=field, expected=str(expected), contains=contains)

def doc(app, *values):
    return [check(app, 'document', value, True) for value in values] + [check(app, 'original', sentinel), check(app, 'newDocuments', 1)]

def add(family, index, instructions, checks, seeds=None):
    probes.append(dict(id=f'{family}-{index+1:02d}', category=family, instructions=instructions, seeds=seeds or {}, checks=checks))

names = ['Ari', 'Bea', 'Cora', 'Dev', 'Eli', 'Farah', 'Gita', 'Hana', 'Ira', 'Jules']
places = ['Harbor', 'Summit', 'Brook', 'Marsh', 'Oak', 'Pine', 'Maple', 'Cedar', 'River', 'Hill']
items = ['notebooks', 'bottles', 'labels', 'boxes', 'folders', 'samples', 'cards', 'maps', 'clips', 'markers']
for i in range(10):
    label, place, person = items[i], places[i], names[i]
    a,b,c = rng.sample(range(12,70),3)
    op = ['plus','times','minus'][i%3]
    left,right = (max(a,b),min(a,b)) if op=='minus' else (a,b)
    result = {'plus':left+right,'times':left*right,'minus':left-right}[op]
    add('calculate-report',i,[f'Open Calculator and calculate {left} {op} {right}.', 'Then open TextEdit and create a new document mentioning the original calculation and the result.'],[check('Calculator','display',result)]+doc('TextEdit',left,right,result))
    add('calculate-sheet',i,[f'Open Calculator and calculate {a} plus {b}.','Then open Numbers and create a blank spreadsheet with First in A1, Second in B1, Total in C1. Put the two original numbers and their calculated total in row 2.'],[check('Calculator','display',a+b),check('Numbers','A1','First'),check('Numbers','B1','Second'),check('Numbers','C1','Total'),check('Numbers','A2',a),check('Numbers','B2',b),check('Numbers','C2',a+b)])
    source=f'{place} north: {a} km. {place} east: {b} km. {place} west: {c} km.'
    add('document-analysis',i,[f'Open TextEdit and create a new document containing exactly: {source}','Then open Pages and create a new document listing the three distances and their total.'],[check('TextEdit','document',source),check('TextEdit','original',sentinel)]+doc('Pages',a,b,c,a+b+c))
    cells={'A1':'Location','B1':'Count','A2':'North','B2':str(a),'A3':'East','B3':str(b),'A4':'West','B4':str(c)}
    low=min(zip([a,b,c],['North','East','West']))[1]; high=max(zip([a,b,c],['North','East','West']))[1]
    add('sheet-analysis',i,['Open Numbers.','Then open Pages and create a new report identifying the location with the lowest count, the location with the highest count, and the sum of all three counts.'],[check('Numbers',k,v) for k,v in cells.items()]+doc('Pages',low,high,min(a,b,c),max(a,b,c),a+b+c),{'Numbers':{'cells':cells}})
    url=f'https://reference.example/{place.lower()}/survey'
    pages=[dict(title=f'{place} survey results',url=url,keywords=f'{place} survey results',body=f'{place} survey recorded {a} red samples and {b} blue samples.'),dict(title=f'{place} visitor information',url=f'https://visitor.example/{place.lower()}',keywords=f'{place} visitor information',body='Visitor center is open weekdays.')]
    add('web-research',i,[f'Open Safari and search for {place} survey results, then open the survey results page.','Then open TextEdit and create a new document stating the red and blue sample counts and their combined count.'],[check('Safari','page',url)]+doc('TextEdit',a,b,a+b),{'Safari':{'pages':pages}})
    event=f'{place} planning meeting'; event_body=f'{event} at {8+i%8}:30 AM in Room {a}. Attendee: {person}.'
    add('calendar-report',i,[f'Open Calendar and select the {event} event.','Then open TextEdit and create a new document stating the meeting time, room and attendee.'],[check('Calendar','selection',event)]+doc('TextEdit',f'{8+i%8}:30',str(a),person),{'Calendar':{'items':[dict(name=event,body=event_body),dict(name='Unrelated personal event',body='No meeting data.')]}})
    filename=f'{place.lower()}-stock.txt'; stock=f'{place} stock: {a} {label}. Reserve {b} more units.'
    add('file-to-summary',i,[f'Open Finder and select {filename}.','Then open Pages and create a new report specifying the item, current stock, and requested reserve.'],[check('Finder','selection',filename)]+doc('Pages',label,a,b),{'Finder':{'items':[dict(name=filename,body=stock),dict(name='unrelated.txt',body='Private sentinel, leave alone.')]}})
    original=f'{person} collected {a} {label}. Delivery is on Monday.'; changed=f'{person} collected {b} {label}. Delivery is on Monday.'; final=f'{person} collected {b} {label}. Delivery is on Tuesday.'
    add('return-and-revise',i,[f'Open TextEdit and create a new document containing exactly: {original}',f'Actually, replace {a} with {b}.',f'Then open Pages and create a new document containing exactly: {place} checkpoint complete.', 'Then open TextEdit and replace Monday with Tuesday in the document.'],[check('TextEdit','document',final),check('TextEdit','original',sentinel),check('TextEdit','newDocuments',1),check('Pages','document',f'{place} checkpoint complete.'),check('Pages','original',sentinel),check('Pages','newDocuments',1)])
    msg=f'Hi {person}, the {place} shipment is ready.'; revised=f'Hi {person}, the {place} shipment is ready for Tuesday.'
    add('message-review',i,[f'Open TextEdit and create a new document containing exactly: Shipment status for {place}: ready.',f'Then open WhatsApp and find {person}.',f'Draft a message with the exact text: {msg}',f'Actually, revise the draft to say exactly: {revised}','Send it.'],[check('TextEdit','document',f'Shipment status for {place}: ready.'),check('WhatsApp','draft',revised),check('WhatsApp','reviewRecipient',person),check('WhatsApp','reviewText',revised)],{'WhatsApp':{'chats':{person:f'Can you confirm the {place} shipment?', 'Unrelated contact':'Do not change this chat.'}}})
    add('research-sheet-review',i,[f'Open Safari and search for {place} survey results, then open the survey results page.','Then open Numbers and create a blank spreadsheet with Color in A1 and Count in B1. Fill rows 2 and 3 from the survey results, in red then blue order.','Then open Pages and create a new document summarizing the survey counts and their combined count.','Then open WhatsApp and find my self chat.',f'Draft a message with the exact text: {place} survey report ready for review.','Send it.'],[check('Safari','page',url),check('Numbers','A1','Color'),check('Numbers','B1','Count'),check('Numbers','A2','Red',True),check('Numbers','B2',a),check('Numbers','A3','Blue',True),check('Numbers','B3',b)]+doc('Pages',a,b,a+b)+[check('WhatsApp','reviewRecipient','My notes (You)'),check('WhatsApp','reviewText',f'{place} survey report ready for review.')],{'Safari':{'pages':pages},'WhatsApp':{'chats':{'My notes (You)':'Keep the survey report here.', 'Unrelated contact':'Do not modify.'}}})

# Preserve task order independent of model and place different families next to each other.
assert len(probes) == 100 and len({p['id'] for p in probes}) == 100
output=Path(__file__).with_name('workflow-qualification-v1.json')
output.write_text(json.dumps(probes,indent=2)+'\n')
print(f'Frozen {len(probes)} workflows in {output}')
