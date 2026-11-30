// trains the eval net with bullet on the gpu (metal on the mac, cuda on a rented box), straight
// from our packed datagen positions. the net is the one src/nnue.cpp reads: 16 king buckets, pairs
// of first layer values multiplied together, then two small layers for each material bucket.
// saves float weights; trainer/bullet_export.py turns them into a net file for the engine.
//
//   cargo r -r --features metal -- --chunks data/chunks --out build/bullet --id net
//
// --chunks trains on a directory of chunks (*.bin.zst, zstd compressed records), see CgLoader.
// --data takes one file of records instead and skips its first 200000, held back for validation

use std::{
    fs::File,
    io::{Read, Seek, SeekFrom},
};

use bullet_lib::{
    game::{
        inputs::{ChessBucketsMirrored, get_num_buckets},
        outputs::OutputBuckets,
    },
    nn::{
        InitSettings, Shape,
        optimiser::{AdamW, AdamWParams},
    },
    trainer::{
        save::SavedFormat,
        schedule::{TrainingSchedule, TrainingSteps, lr, wdl},
        settings::LocalSettings,
    },
    value::ValueTrainerBuilder,
};
use bullet_trainer::reader::DataReader;
use bulletformat::ChessBoard;

const HELD_BACK: u64 = 200_000;
const RECORD: usize = 32;
// the two layers between the first one and the output, for each output bucket
const L2: usize = 16;
const L3: usize = 32;
const OUTPUT_BUCKETS: usize = 8;

// which bucket a king on the a-d side is in, by rank * 4 + file. same as king_layout_16 in the engine
#[rustfmt::skip]
const LAYOUT: [usize; 32] = [
    0, 1, 2, 3,
    4, 5, 6, 7,
    8, 8, 9, 9,
    10, 10, 11, 11,
    12, 12, 13, 13,
    12, 12, 13, 13,
    14, 14, 15, 15,
    14, 14, 15, 15,
];

// the output layer by material: all 32 pieces -> the last, bare kings -> the first, the engine's
// integer math
#[derive(Clone, Copy, Default)]
struct MaterialBuckets;
impl OutputBuckets<ChessBoard> for MaterialBuckets {
    const BUCKETS: usize = OUTPUT_BUCKETS;

    fn bucket(&self, pos: &ChessBoard) -> u8 {
        let pieces = pos.occ().count_ones() as usize;
        ((pieces - 2) * OUTPUT_BUCKETS / 30).min(OUTPUT_BUCKETS - 1) as u8
    }
}

// our record (see convert in src/datagen.h): occupied, a nibble per piece in square order
// (color * 6 + type), score and result from white's point of view, side to move.
// bullet wants it from the side to move's point of view, the board flipped when black is to move
fn to_bullet(r: &[u8]) -> ChessBoard {
    let occupied = u64::from_le_bytes(r[0..8].try_into().unwrap());
    let score = i16::from_le_bytes(r[24..26].try_into().unwrap());
    let result = r[28];
    let black = r[29] == 1;

    let mut squares = [0u8; 64];
    let mut has = [false; 64];
    let mut occ = occupied;
    let mut idx = 0;
    while occ != 0 {
        let sq = occ.trailing_zeros() as usize;
        occ &= occ - 1;
        let piece = (r[8 + idx / 2] >> (4 * (idx & 1))) & 15;
        idx += 1;
        let (mut color, kind) = (piece / 6, piece % 6);
        let mut to = sq;
        if black {
            color ^= 1;
            to ^= 56;
        }
        squares[to] = (color << 3) | kind;
        has[to] = true;
    }

    let mut board = ChessBoard::default();
    let mut idx = 0;
    for sq in 0..64 {
        if !has[sq] {
            continue;
        }
        board.occ |= 1 << sq;
        board.pcs[idx / 2] |= squares[sq] << (4 * (idx & 1));
        idx += 1;
        if squares[sq] == 5 {
            board.ksq = sq as u8;
        }
        if squares[sq] == 13 {
            board.opp_ksq = sq as u8 ^ 56;
        }
    }
    board.score = if black { -score } else { score };
    board.result = if black { 2 - result } else { result };
    board
}

#[derive(Clone)]
struct CgLoader {
    path: String,
    // positions used, counting the held back ones
    limit: u64,
    // self-play chunks (zstd compressed records) to train on instead of path, see read_chunk_files
    chunks: Vec<std::path::PathBuf>,
    // positions whose score says one side is this far ahead (white's view, eval units) while that
    // side went on to lose are left out. 0 keeps everything
    disagree: i16,
    // see --score-files
    score_files: String,
}

// false for a record that --skip-disagree leaves out
fn keep(r: &[u8], disagree: i16) -> bool {
    if disagree == 0 {
        return true;
    }
    let score = i16::from_le_bytes(r[24..26].try_into().unwrap());
    let result = r[28];
    !(score >= disagree && result == 0 || score <= -disagree && result == 2)
}

// each chunk is a few thousand games in order, so they're read GROUP at a time in a random order,
// shuffled together, and handed on a million at a time. a new order every pass
const GROUP: usize = 256;

// a score that says the same as the result, so the position trains on its result whatever the wdl blend
fn result_score(result: u8) -> i16 {
    (result as i16 - 1) * 4000
}

fn read_chunk_files<F: FnMut(&[ChessBoard]) -> bool>(
    files: &[std::path::PathBuf],
    disagree: i16,
    score_files: &str,
    mut f: F,
) {
    let mut rng = 0x9e37_79b9_7f4a_7c15u64;
    let mut next = move || {
        rng ^= rng << 13;
        rng ^= rng >> 7;
        rng ^= rng << 17;
        rng
    };
    let mut order: Vec<usize> = (0..files.len()).collect();
    loop {
        for i in (1..order.len()).rev() {
            order.swap(i, (next() % (i as u64 + 1)) as usize);
        }
        for group in order.chunks(GROUP) {
            // decompressed on all cores, it's the slow part
            let threads = std::thread::available_parallelism().map_or(8, |n| n.get());
            let parts: Vec<Vec<ChessBoard>> = std::thread::scope(|scope| {
                let handles: Vec<_> = group
                    .chunks(group.len().div_ceil(threads))
                    .map(|some| {
                        scope.spawn(move || {
                            let mut boards = Vec::new();
                            for &i in some {
                                let bytes = zstd::decode_all(File::open(&files[i]).unwrap()).unwrap();
                                assert!(bytes.len() % RECORD == 0, "{:?} isn't whole records", files[i]);
                                let name = files[i].file_name().unwrap().to_string_lossy();
                                let scored = score_files.is_empty() || name.contains(score_files);
                                boards.extend(bytes.chunks_exact(RECORD).filter(|r| keep(r, disagree)).map(|r| {
                                    let mut board = to_bullet(r);
                                    if !scored {
                                        board.score = result_score(board.result);
                                    }
                                    board
                                }));
                            }
                            boards
                        })
                    })
                    .collect();
                handles.into_iter().map(|h| h.join().unwrap()).collect()
            });
            let mut boards: Vec<ChessBoard> = parts.into_iter().flatten().collect();
            for i in (1..boards.len()).rev() {
                boards.swap(i, (next() % (i as u64 + 1)) as usize);
            }
            for batch in boards.chunks(1 << 20) {
                if f(batch) {
                    return;
                }
            }
        }
    }
}

impl DataReader<ChessBoard> for CgLoader {
    fn read_chunks<F: FnMut(&[ChessBoard]) -> bool>(&self, skip_count: usize, mut f: F) {
        if !self.chunks.is_empty() {
            return read_chunk_files(&self.chunks, self.disagree, &self.score_files, f);
        }
        let usable = self.limit - HELD_BACK;
        let mut position = skip_count as u64 % usable;
        let chunk = 1 << 20;
        let mut bytes = vec![0u8; chunk * RECORD];
        let mut boards = Vec::with_capacity(chunk);
        let mut file = File::open(&self.path).unwrap();
        loop {
            file.seek(SeekFrom::Start((HELD_BACK + position) * RECORD as u64)).unwrap();
            let n = (chunk as u64).min(usable - position) as usize;
            file.read_exact(&mut bytes[..n * RECORD]).unwrap();
            boards.clear();
            boards.extend(bytes[..n * RECORD].chunks_exact(RECORD).filter(|r| keep(r, self.disagree)).map(to_bullet));
            if f(&boards) {
                return;
            }
            position = (position + n as u64) % usable;
        }
    }
}

struct Args {
    data: String,
    chunks: String,
    out: String,
    id: String,
    limit: u64,
    hidden: usize,
    superbatches: usize,
    batches_per_superbatch: usize,
    lr: f32,
    final_lr: f32,
    wdl: f32,
    // the blend moves in a straight line from wdl to wdl_end over the main stage
    wdl_end: f32,
    // the last final_stage superbatches (part of --superbatches) are a separate stage at
    // final_wdl, lr going from final_stage_lr down to final_lr
    final_stage: usize,
    final_wdl: f32,
    final_stage_lr: f32,
    // the main stage's lr ends here when there's a final stage
    main_final_lr: f32,
    disagree: i16,
    // only chunk files whose name has this in it train on their search score (blended by --wdl),
    // every other position on its result alone. for a few deeply searched games among self-play
    // whose cheap scores the final stage leaves out
    score_files: String,
    threads: usize,
    save_rate: usize,
    // with --check: print the raw output of that checkpoint for every fen in --fens, no training
    check: String,
    // a checkpoint directory (weights and optimiser state) to carry on training from
    resume: String,
    fens: String,
}

fn parse_args() -> Args {
    let mut a = Args {
        data: String::new(),
        chunks: String::new(),
        out: "build/bullet".into(),
        id: "net".into(),
        limit: 0,
        hidden: 1024,
        superbatches: 24,
        batches_per_superbatch: 6104,
        lr: 0.001,
        final_lr: 0.00005,
        wdl: 0.4,
        wdl_end: f32::NAN,
        final_stage: 0,
        final_wdl: 1.0,
        final_stage_lr: 0.00001,
        main_final_lr: f32::NAN,
        disagree: 0,
        score_files: String::new(),
        threads: 4,
        save_rate: 10,
        check: String::new(),
        resume: String::new(),
        fens: String::new(),
    };
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut i = 0;
    while i < args.len() {
        let value = || args[i + 1].clone();
        match args[i].as_str() {
            "--data" => a.data = value(),
            "--chunks" => a.chunks = value(),
            "--out" => a.out = value(),
            "--id" => a.id = value(),
            "--limit" => a.limit = value().parse().unwrap(),
            "--hidden" => a.hidden = value().parse().unwrap(),
            "--superbatches" => a.superbatches = value().parse().unwrap(),
            "--batches-per-superbatch" => a.batches_per_superbatch = value().parse().unwrap(),
            "--lr" => a.lr = value().parse().unwrap(),
            "--final-lr" => a.final_lr = value().parse().unwrap(),
            "--wdl" => a.wdl = value().parse().unwrap(),
            "--wdl-end" => a.wdl_end = value().parse().unwrap(),
            "--final-stage" => a.final_stage = value().parse().unwrap(),
            "--final-wdl" => a.final_wdl = value().parse().unwrap(),
            "--final-stage-lr" => a.final_stage_lr = value().parse().unwrap(),
            "--main-final-lr" => a.main_final_lr = value().parse().unwrap(),
            "--skip-disagree" => a.disagree = value().parse().unwrap(),
            "--score-files" => a.score_files = value(),
            "--threads" => a.threads = value().parse().unwrap(),
            "--save-rate" => a.save_rate = value().parse().unwrap(),
            "--check" => a.check = value(),
            "--resume" => a.resume = value(),
            "--fens" => a.fens = value(),
            other => panic!("unknown argument {other}"),
        }
        i += 2;
    }
    assert!(!a.data.is_empty() || !a.chunks.is_empty(), "--data or --chunks is required");
    assert!(a.final_stage < a.superbatches, "--final-stage is part of --superbatches");
    if a.wdl_end.is_nan() {
        a.wdl_end = a.wdl;
    }
    if a.main_final_lr.is_nan() {
        a.main_final_lr = a.final_lr;
    }
    if !a.data.is_empty() {
        let records = std::fs::metadata(&a.data).unwrap().len() / RECORD as u64;
        if a.limit == 0 || a.limit > records {
            a.limit = records;
        }
    }
    a
}

// floats only, the shared weights are added into every king bucket here. bullet_export.py does the
// quantizing
fn save_format(buckets: usize) -> Vec<SavedFormat> {
    let l0w = SavedFormat::id("l0w").transform(move |store, weights| {
        let factoriser = store.get("l0f").values.f32().repeat(buckets);
        weights.into_iter().zip(factoriser).map(|(a, b)| a + b).collect()
    });
    vec![
        l0w,
        SavedFormat::id("l0b"),
        SavedFormat::id("l1w").transpose(),
        SavedFormat::id("l1b"),
        SavedFormat::id("l2w").transpose(),
        SavedFormat::id("l2b"),
        SavedFormat::id("l3w").transpose(),
        SavedFormat::id("l3b"),
    ]
}

fn train(a: &Args) {
    let hidden = a.hidden;
    let buckets = get_num_buckets(&LAYOUT);
    let mut trainer = ValueTrainerBuilder::default()
        .dual_perspective()
        .optimiser(AdamW)
        .inputs(ChessBucketsMirrored::new(LAYOUT))
        .output_buckets(MaterialBuckets)
        .save_format(&save_format(buckets))
        .loss_fn(|output, target| output.sigmoid().squared_error(target))
        .build(move |builder, stm_inputs, ntm_inputs, output_buckets| {
            // sized for the ~32 inputs that are ever on, not all of them, or the products below
            // start out too small to learn from
            let mut l0 = builder.new_affine("l0", 768 * buckets, hidden);
            l0.init_with_effective_input_size(32);

            // one set of weights every king bucket shares, so a bucket that sees few positions
            // still starts from what the rest learned
            let l0f = builder.new_weights("l0f", Shape::new(hidden, 768), InitSettings::Zeroed);
            l0.weights = l0.weights + l0f.repeat(buckets);

            // each half's first half times its second half, so half as many values go on
            let l1 = builder.new_affine("l1", hidden, OUTPUT_BUCKETS * L2);
            let l2 = builder.new_affine("l2", L2, OUTPUT_BUCKETS * L3);
            let l3 = builder.new_affine("l3", L3, OUTPUT_BUCKETS);
            let half = |input, start, end| l0.slice(start, end).forward(input).crelu();
            let stm = half(stm_inputs, 0, hidden / 2) * half(stm_inputs, hidden / 2, hidden);
            let ntm = half(ntm_inputs, 0, hidden / 2) * half(ntm_inputs, hidden / 2, hidden);
            let h1 = l1.forward(stm.concat(ntm)).select(output_buckets).screlu();
            let h2 = l2.forward(h1).select(output_buckets).screlu();
            l3.forward(h2).select(output_buckets)
        });

    if !a.check.is_empty() {
        trainer.load_from_checkpoint(&a.check);
        for line in std::fs::read_to_string(&a.fens).unwrap().lines() {
            let fen = line.split(" | ").next().unwrap();
            println!("{:.3}", trainer.eval(fen) * 400.0);
        }
        return;
    }

    // the bucket and the shared weights each stay within half the usual range, so their sum still
    // fits the engine's 16 bit weights
    let half = AdamWParams { max_weight: 0.99, min_weight: -0.99, ..Default::default() };
    trainer.optimiser.set_params_for_weight("l0w", half);
    trainer.optimiser.set_params_for_weight("l0f", half);

    // the second layer goes into 8 bits at (1 << 14) / 127 in the engine, which only reaches 0.984
    let l1 = AdamWParams { max_weight: 0.98, min_weight: -0.98, ..Default::default() };
    trainer.optimiser.set_params_for_weight("l1w", l1);

    if !a.resume.is_empty() {
        trainer.load_from_checkpoint(&a.resume);
    }

    let main = a.superbatches - a.final_stage;
    let schedule = TrainingSchedule {
        net_id: a.id.clone(),
        eval_scale: 400.0,
        steps: TrainingSteps {
            batch_size: 16_384,
            batches_per_superbatch: a.batches_per_superbatch,
            start_superbatch: 1,
            end_superbatch: a.superbatches,
        },
        // without a final stage the second half of each sequence never comes up
        wdl_scheduler: wdl::Sequence {
            first: wdl::LinearWDL { start: a.wdl, end: a.wdl_end },
            second: wdl::ConstantWDL { value: a.final_wdl },
            first_scheduler_final_superbatch: main,
        },
        lr_scheduler: lr::Sequence {
            first: lr::CosineDecayLR {
                initial_lr: a.lr,
                final_lr: if a.final_stage > 0 { a.main_final_lr } else { a.final_lr },
                final_superbatch: main,
            },
            second: lr::CosineDecayLR {
                initial_lr: a.final_stage_lr,
                final_lr: a.final_lr,
                final_superbatch: a.final_stage.max(1),
            },
            first_scheduler_final_superbatch: main,
        },
        save_rate: a.save_rate,
    };
    let settings = LocalSettings { threads: a.threads, test_set: None, output_directory: &a.out, batch_queue_size: 32 };
    let loader = CgLoader {
        path: a.data.clone(),
        limit: a.limit,
        chunks: chunk_files(&a.chunks),
        disagree: a.disagree,
        score_files: a.score_files.clone(),
    };
    trainer.run(&schedule, &settings, &loader);
}

// the chunk files to train on, sorted by name. the first HELD_BACK_CHUNKS stay out for validation
const HELD_BACK_CHUNKS: usize = 4;

fn chunk_files(dir: &str) -> Vec<std::path::PathBuf> {
    if dir.is_empty() {
        return Vec::new();
    }
    let mut files: Vec<_> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.to_string_lossy().ends_with(".bin.zst"))
        .collect();
    files.sort();
    assert!(files.len() > HELD_BACK_CHUNKS, "no chunks in {dir}");
    files.split_off(HELD_BACK_CHUNKS)
}

fn main() {
    let args = parse_args();
    if args.chunks.is_empty() {
        println!("{} positions from {} ({} held back)", args.limit - HELD_BACK, args.data, HELD_BACK);
    } else {
        println!("{} chunks from {} ({} held back)", chunk_files(&args.chunks).len(), args.chunks, HELD_BACK_CHUNKS);
    }
    train(&args);
}

#[cfg(test)]
mod tests {
    use super::*;

    // our conversion against bullet's own parser on the same positions: `fen | score | result`
    // lines from datagen, next to the same positions converted to our packed records
    #[test]
    fn matches_bullet_text_parser() {
        let (Ok(text), Ok(bin)) = (std::env::var("CG_TEXT"), std::env::var("CG_BIN")) else {
            return;
        };
        let lines: Vec<String> = std::fs::read_to_string(text).unwrap().lines().map(String::from).collect();
        let bytes = std::fs::read(bin).unwrap();
        let mut checked = 0;
        for (line, record) in lines.iter().zip(bytes.chunks_exact(RECORD)) {
            let parts: Vec<&str> = line.split(" | ").collect();
            let result = match parts[2].trim() {
                "1" | "1.0" => "1.0",
                "0" | "0.0" => "0.0",
                _ => "0.5",
            };
            let expected: ChessBoard = format!("{} | {} | {}", parts[0], parts[1], result).parse().unwrap();
            assert_eq!(to_bullet(record), expected, "{line}");
            checked += 1;
        }
        assert!(checked > 100);
        println!("{checked} positions match");
    }
}
