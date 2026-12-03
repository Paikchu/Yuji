"""从仓库中的真人录音与本机系统声音重建 ASR100 的 100 条冻结音频。"""
import argparse
from array import array
import hashlib
import io
import json
import math
from pathlib import Path
import random
import subprocess
import tempfile
import urllib.request
import wave
import zipfile

ROOT = Path(__file__).resolve().parent
SOURCES = {
    'ASCEND': ('CAiRE/ASCEND', '737e9800ae31be9932ba8464c80366559bd28424',
               'main/test-00000-of-00001.parquet', 'a4c81d2b5ed6124f052089a695972808c16e0ce0c365ec9773c5d1a8fcf043a7'),
    'FLEURS': ('google/fleurs', '168de341b3db6859a9bac1c50a2ef5e3b47647e0',
               'cmn_hans_cn/test/0000.parquet', '87c0aebbe183f3a36ac87b5c3421b6ab57036824744ff695029a3f858e7622fd'),
}


def sha_file(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def human_clips(cases, cache):
    import pyarrow.parquet as pq
    clips = {}
    for source, (repo, revision, filename, digest) in SOURCES.items():
        path = cache / (source.lower() + '-test.parquet')
        if not path.exists():
            url = f'https://huggingface.co/datasets/{repo}/resolve/{revision}/{filename}'
            tmp = path.with_suffix('.part')
            urllib.request.urlretrieve(url, tmp)
            if sha_file(tmp) != digest:
                raise ValueError(f'{source} 下载校验失败')
            tmp.replace(path)
        if sha_file(path) != digest:
            raise ValueError(f'{path} 与锁定版本不符')
        indices = {c['source']['row']: c for c in cases if c['source']['kind'] == source}
        offset = 0
        for batch in pq.ParquetFile(path).iter_batches(batch_size=16, columns=['audio']):
            for index in range(offset, offset + len(batch)):
                if index in indices:
                    c = indices[index]
                    audio = batch.column(0)[index - offset].as_py()
                    if audio['path'] != c['source']['file']:
                        raise ValueError(f'{source} 索引或文件名不符')
                    clips[c['id']] = subprocess.run(
                        ['ffmpeg', '-v', 'error', '-i', 'pipe:0', '-ac', '1', '-ar', '16000',
                         '-f', 's16le', 'pipe:1'], input=audio['bytes'], capture_output=True, check=True).stdout
            offset += len(batch)
    return clips


def mixed_noise(pcm, seed, snr_db):
    signal = array('h', pcm)
    rng = random.Random(seed)
    noise = [rng.gauss(0, 1) for _ in signal]
    gain = math.sqrt(sum(v*v for v in signal) / (sum(n*n for n in noise) * 10**(snr_db/10)))
    mixed = [v + gain*n for v, n in zip(signal, noise)]
    headroom = min(1, 32767 / max(map(abs, mixed)))
    return array('h', (round(v * headroom) for v in mixed)).tobytes()


def wav_bytes(pcm):
    output = io.BytesIO()
    with wave.open(output, 'wb') as f:
        f.setparams((1, 2, 16000, 0, 'NONE', 'not compressed'))
        f.writeframes(pcm)
    return output.getvalue()


def human_wavs(cases, cache):
    human = [case for case in cases if case['source']['kind'] != 'tts']
    if cache is None:
        with zipfile.ZipFile(ROOT/'human-audio.zip') as package:
            return {case['id']: package.read(case['id'] + '.wav') for case in human}

    cache.mkdir(parents=True, exist_ok=True)
    clips = human_clips(cases, cache)
    recordings = {}
    for case in human:
        source = case['source']
        if source['kind'] == 'noise':
            pcm = mixed_noise(clips[source['base']], source['seed'], source['snr_db'])
        else:
            pcm = clips[case['id']]
        recordings[case['id']] = wav_bytes(pcm)
    return recordings


def system_voice_wav(source, path):
    subprocess.run(['say', '-v', source['voice'], '-r', str(source['rate']), '--file-format=WAVE',
                    '--data-format=LEI16@16000', '-o', path, source['spoken']], check=True)
    with wave.open(str(path), 'rb') as f:
        return wav_bytes(f.readframes(f.getnframes()))


def rebuild(output, cache=None):
    cases = [json.loads(s) for s in (ROOT/'cases.jsonl').read_text().splitlines()]
    recordings = human_wavs(cases, cache)
    with tempfile.TemporaryDirectory(dir=output.parent) as directory:
        temp = Path(directory)
        new_archive = temp/'audio.zip'
        with zipfile.ZipFile(new_archive, 'x') as archive:
            for case in cases:
                key = case['id']
                source = case['source']
                name = key + '.wav'
                wav = system_voice_wav(source, temp/name) if source['kind'] == 'tts' else recordings[key]
                if hashlib.sha256(wav).hexdigest() != case['sha256']:
                    raise ValueError(f'{key} 波形与基线不符。请核对真人音频包或 macOS 系统声音版本。')
                member = zipfile.ZipInfo(name, date_time=(2026, 12, 2, 0, 0, 0))
                archive.writestr(member, wav, compress_type=zipfile.ZIP_DEFLATED)
        # Publish a complete archive atomically, without replacing an existing file.
        output.hardlink_to(new_archive)
    print(f'已重建并核对 {len(cases)} 条音频，保存至 {output}', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', nargs='?', type=Path, default=ROOT/'audio.zip', help='新的 ZIP 路径')
    parser.add_argument('--cache', type=Path, help='从官方 Parquet 重建真人部分时使用的缓存目录')
    args = parser.parse_args()
    if args.output.exists():
        parser.error(f'{args.output} 已存在，请指定新路径')
    rebuild(args.output, args.cache)
