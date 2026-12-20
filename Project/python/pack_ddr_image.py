"""Pack compact full-system exports into per-convolution 16-bit DDR records.
Word addresses are zero based; physical byte address = 2 * word address.
Weight bits 7:0, index bits 10:8, remaining bits zero. 32-bit low word first.
"""
import argparse, csv, json, struct, hashlib
from pathlib import Path

def pack(src,out):
    def read(name,n,bits):
        p=src/(name+'.mem'); a=[int(x,16) for x in p.read_text().split()]
        if len(a)!=n or any(x<0 or x>=1<<bits for x in a):
            raise ValueError(f'{p}: expected {n} unsigned {bits}-bit hex patterns, got {len(a)}')
        return a
    W=[read(f'eng{i}_weights',n,8) for i,n in enumerate([207872,218880,1536])]
    I=[read(f'eng{i}_indices',len(w),3) for i,w in enumerate(W)]
    B=[read(f'eng{i}_bias',n,32) for i,n in enumerate([1024,1008,96])]
    stem=read('stem_mult',16,32); m1=read('block_conv1_mult',1728,32); m2=read('block_main_mult',1728,32)
    ids=read('block_id_shortcut_mult',27,32); ps=read('proj_shortcut_mult',128,32); pi=read('proj_in_mult',2,32)
    ir=read('block_in_requant_mult',27,32); en=read('block_in_requant_en',27,1); gap=read('gap_mult',1,32)
    fw=read('fc_weights',320,8); fi=read('fc_indices',320,3); fb=read('fc_bias',10,32)
    words=[]; rows=[]; wi=[0]*3; bi=[0]*3
    def put32(a):
        return [v for x in a for v in (x&65535,x>>16)]
    def record(name,w,i,b,m,extra=()):
        start=len(words); pw=[x|(y<<8) for x,y in zip(w,i)]; assert len(w)==len(i)
        words.extend(pw); bo=len(words); words.extend(put32(b)); mo=len(words); words.extend(put32(m)); eo=len(words); words.extend(put32(extra))
        assert [x&255 for x in words[start:bo]]==w and [(x>>8)&7 for x in words[start:bo]]==i
        def decode(a,z):return [words[k]|(words[k+1]<<16) for k in range(a,z,2)]
        assert decode(bo,mo)==b and decode(mo,eo)==m and decode(eo,len(words))==list(extra)
        rows.append(dict(record=name,base_word=start,base_byte=2*start,word_count=len(words)-start,weight_words=len(w),bias_word=bo,bias_count=len(b),mult_word=mo,mult_count=len(m),extra_word=eo,extra_count=len(extra)))
    def conv(name,e,ic,oc,k,m,extra=()):
        n=oc*((ic*k*k+31)//32)*16; a=wi[e]; b=bi[e]
        record(name,W[e][a:a+n],I[e][a:a+n],B[e][b:b+oc],m,extra)
        wi[e]+=n;bi[e]+=oc
    conv('stem',0,3,16,3,stem)
    for b in range(27):
        s=b//9+1; j=b%9; oc=16<<(s-1); ic=oc//2 if j==0 and s>1 else oc; name=f'layer{s}.{j}'
        a=m1[b*64:(b+1)*64]; z=m2[b*64:(b+1)*64]
        if any(a[oc:]+z[oc:]): raise ValueError('Nonzero padded multiplier')
        conv(name+'.conv1',0,ic,oc,3,a[:oc],(en[b],ir[b]))
        conv(name+'.conv2',1,oc,oc,3,z[:oc],(ids[b],))
        if j==0 and s>1:
            p=s-2; q=ps[p*64:(p+1)*64]
            if any(q[oc:]): raise ValueError('Nonzero projection padding')
            conv(name+'.projection',2,ic,oc,1,q[:oc],(pi[p],))
    assert wi==list(map(len,W)) and bi==list(map(len,B)),(wi,bi)
    record('fc',fw,fi,fb,[],gap)
    assert len(words)<67108864
    out.mkdir(parents=True,exist_ok=True)
    binary=struct.pack('<'+'H'*len(words),*words)
    (out/'ddr_image.bin').write_bytes(binary)
    (out/'ddr_image.mem').write_text(''.join(f'{w:04X}\n' for w in words))
    with (out/'ddr_address_map.csv').open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=list(rows[0]));writer.writeheader();writer.writerows(rows)
    (out/'ddr_address_map.json').write_text(json.dumps({'format':'weight[7:0], index[10:8]; 32-bit low half first; extra: conv1 enable,input multiplier; conv2 identity multiplier; projection input multiplier; fc GAP multiplier','records':rows,'words':len(words),'sha256':hashlib.sha256(binary).hexdigest()},indent=2))
    for r in rows: print(f"PASS: {r['record']:24s} base={r['base_word']:7d} words={r['word_count']:6d}")
    print(f'ALL {len(rows)} RECORDS PACKED AND ROUND-TRIP VERIFIED: {len(words)} words, {len(binary)} bytes')
    print('Largest record:',max(r['word_count'] for r in rows),'words')
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--src',type=Path,default=Path('memory/resnet56_all5/full_system'));p.add_argument('--out',type=Path,default=Path('memory/ddr_packed'));a=p.parse_args();pack(a.src,a.out)
