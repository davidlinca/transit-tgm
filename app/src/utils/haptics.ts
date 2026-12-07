import * as Haptics from 'expo-haptics';

/** Feedback tactil discret la atingeri. */
export const tap = () => {
  void Haptics.selectionAsync().catch(() => {});
};
