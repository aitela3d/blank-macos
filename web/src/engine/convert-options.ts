import { kindOf, type Format } from './formats'

/** What the phone converts to: only formats that are written fast and without heating it up. */
export const photoTargets = ['jpeg', 'png', 'webp', 'gif', 'pdf'] as const
export const videoTargets = ['mp4', 'mov', 'm4a', 'mp3', 'wav'] as const
export const audioTargets = ['mp3', 'm4a', 'wav'] as const
export const qualities = ['high', 'medium', 'compact'] as const
export type PhotoTarget = (typeof photoTargets)[number]
export type VideoTarget = (typeof videoTargets)[number]
export type AudioTarget = (typeof audioTargets)[number]
export type Quality = (typeof qualities)[number]

export interface ConvertValues { photo: PhotoTarget; video: VideoTarget; audio: AudioTarget; quality: Quality; removeMetadata: boolean }

/** The stored choice; anything unknown in it is replaced by the standard one. */
export function convertValues(stored: unknown): ConvertValues {
  const value = (typeof stored === 'object' && stored !== null ? stored : {}) as Record<string, unknown>
  const oneOf = <T extends string>(list: readonly T[], choice: unknown, standard: T) => list.find((item) => item === choice) ?? standard
  return {
    photo: oneOf(photoTargets, value.photo, 'jpeg'), video: oneOf(videoTargets, value.video, 'mp4'), audio: oneOf(audioTargets, value.audio, 'mp3'),
    quality: oneOf(qualities, value.quality, 'high'), removeMetadata: value.removeMetadata !== false,
  }
}

export function targetFor(format: Format, values: ConvertValues): Format | null {
  const kind = kindOf(format)
  return kind === 'document' ? null : kind === 'raw' ? values.photo : values[kind]
}
/** Nothing is lost in these formats, so there is no quality to choose. */
export const isLossless = (target: Format) => ['png', 'gif', 'wav', 'mp4', 'mov'].includes(target)
/** The file already is what was asked for. */
export const isSame = (format: Format, target: Format, quality: Quality) => format === target && (quality === 'high' || isLossless(target))
