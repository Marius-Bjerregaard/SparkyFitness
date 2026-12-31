import '@testing-library/jest-dom';
import { act, render, screen } from '@testing-library/react';
import { Toaster } from '@/components/ui/toaster';
import { toast } from '@/hooks/use-toast';

describe('toast duration', () => {
  beforeEach(() => jest.useFakeTimers());
  afterEach(() => {
    act(() => jest.runAllTimers());
    jest.useRealTimers();
  });

  const shown = () => screen.queryByText('Message') !== null;

  it('closes an ordinary toast after 3 seconds', () => {
    render(<Toaster />);
    act(() => void toast({ title: 'Message' }));
    act(() => jest.advanceTimersByTime(2900));
    expect(shown()).toBe(true);
    act(() => jest.advanceTimersByTime(200));
    expect(shown()).toBe(false);
  });

  it('keeps an error toast for 8 seconds', () => {
    render(<Toaster />);
    act(() => void toast({ title: 'Message', variant: 'destructive' }));
    act(() => jest.advanceTimersByTime(7900));
    expect(shown()).toBe(true);
    act(() => jest.advanceTimersByTime(200));
    expect(shown()).toBe(false);
  });

  it('respects a duration given by the caller', () => {
    render(<Toaster />);
    act(
      () =>
        void toast({
          title: 'Message',
          variant: 'destructive',
          duration: 1000,
        })
    );
    act(() => jest.advanceTimersByTime(1100));
    expect(shown()).toBe(false);
  });
});
