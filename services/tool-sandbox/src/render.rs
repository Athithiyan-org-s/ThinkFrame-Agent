//! Bounded deterministic rendering. No codecs, filesystem, subprocess, model
//! downloads, external calls, or user-provided executable instructions.
use serde::Deserialize;
use serde_json::{Value,json};
use sha2::{Sha256,Digest};
use std::fmt::Write;

const BAD:&str="INVALID_MEDIA_DESIGN";
const SIDE:usize=128;
const RATE:usize=8000;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Shape { kind:ShapeKind,x:u16,y:u16,w:u16,h:u16,color:usize }
#[derive(Deserialize,Clone,Copy)]
#[serde(rename_all="lowercase")]
enum ShapeKind { Box, Oval }
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Note { start_ms:u16,length_ms:u16,frequency_hz:u16,gain:u16 }
#[derive(Deserialize)]
#[serde(tag="kind",rename_all="lowercase",deny_unknown_fields)]
enum Design {
    Graphic { palette:Vec<[u8;3]>, shapes:Vec<Shape> },
    Melody { duration_ms:u16, notes:Vec<Note> },
}

fn graphic(palette:&[[u8;3]],shapes:&[Shape])->Result<Vec<u8>,&'static str>{
    if !(2..=16).contains(&palette.len()) || !(1..=16).contains(&shapes.len()) {return Err(BAD);}
    let mut pixels=vec![0u8;SIDE*SIDE];
    for s in shapes {
        let (x,y,w,h)=(s.x as usize,s.y as usize,s.w as usize,s.h as usize);
        if w==0 || h==0 || x+w>SIDE || y+h>SIDE || s.color>=palette.len(){return Err(BAD);}
        for row in 0..h {
            for col in 0..w {
                let (dx,dy)=(2*col as i64+1-w as i64,2*row as i64+1-h as i64);
                let (a,b)=(w as i64,h as i64);
                if matches!(s.kind,ShapeKind::Box) || dx*dx*b*b+dy*dy*a*a<=a*a*b*b {
                    pixels[(y+row)*SIDE+x+col]=s.color as u8;
                }
            }
        }
    }
    // Windows BITMAPINFOHEADER, 8-bit indexed, bottom-up, exact row padding
    // (128 bytes is already divisible by four). No embedded metadata.
    let offset=54+4*palette.len();
    let mut out=Vec::with_capacity(offset+pixels.len());
    out.extend(b"BM");
    out.extend(((offset+pixels.len()) as u32).to_le_bytes());
    out.extend([0;4]);out.extend((offset as u32).to_le_bytes());
    out.extend(40u32.to_le_bytes());out.extend((SIDE as i32).to_le_bytes());out.extend((SIDE as i32).to_le_bytes());
    out.extend(1u16.to_le_bytes());out.extend(8u16.to_le_bytes());out.extend(0u32.to_le_bytes());
    out.extend((pixels.len() as u32).to_le_bytes());out.extend([0;8]);
    out.extend((palette.len() as u32).to_le_bytes());out.extend(0u32.to_le_bytes());
    for &[r,g,b] in palette{out.extend([b,g,r,0]);}
    for row in pixels.chunks_exact(SIDE).rev(){out.extend(row);}
    Ok(out)
}

fn melody(duration:u16,notes:&[Note])->Result<Vec<u8>,&'static str>{
    if !(100..=2000).contains(&duration) || !(1..=16).contains(&notes.len()) ||
       notes.iter().any(|n|n.length_ms<25 || u32::from(n.start_ms)+u32::from(n.length_ms)>u32::from(duration) ||
           !(80..=2000).contains(&n.frequency_hz) || !(1..=1000).contains(&n.gain)){return Err(BAD);}
    let frames=usize::from(duration)*8;
    let mut out=Vec::with_capacity(44+frames);
    out.extend(b"RIFF");out.extend((36+frames as u32).to_le_bytes());out.extend(b"WAVEfmt ");
    out.extend(16u32.to_le_bytes());out.extend(1u16.to_le_bytes());out.extend(1u16.to_le_bytes());
    out.extend((RATE as u32).to_le_bytes());out.extend((RATE as u32).to_le_bytes());
    out.extend(1u16.to_le_bytes());out.extend(8u16.to_le_bytes());out.extend(b"data");
    out.extend((frames as u32).to_le_bytes());
    for frame in 0..frames {
        let mut sum=0i64;let mut voices=0i64;
        for n in notes {
            let start=usize::from(n.start_ms)*8;let length=usize::from(n.length_ms)*8;
            if frame<start || frame>=start+length {continue;}
            let position=frame-start;let phase=(position*usize::from(n.frequency_hz))%RATE;
            // Integer triangle oscillator and 10-ms bounded attack/release.
            let triangle=if phase<RATE/2{(phase as i64)*4*127/RATE as i64-127}
                else{(RATE-phase) as i64*4*127/RATE as i64-127};
            let envelope=position.min(length-1-position).min(80) as i64;
            sum+=triangle*i64::from(n.gain)*envelope/80000;voices+=1;
        }
        out.push((128+if voices==0{0}else{sum/voices}).clamp(0,255) as u8);
    }
    Ok(out)
}

pub fn render(input:&str)->Result<Value,&'static str>{
    if input.len()>4096{return Err(BAD);}
    let design:Design=serde_json::from_str(input).map_err(|_|BAD)?;
    let (mime,data)=match design{
        Design::Graphic{palette,shapes}=>("image/bmp",graphic(&palette,&shapes)?),
        Design::Melody{duration_ms,notes}=>("audio/wav",melody(duration_ms,&notes)?),
    };
    let mut hex=String::with_capacity(data.len()*2);
    for byte in &data{write!(&mut hex,"{byte:02x}").map_err(|_|BAD)?;}
    Ok(json!({"mime":mime,"bytes":data.len(),"sha256":format!("{:x}",Sha256::digest(&data)),"hex":hex}))
}
