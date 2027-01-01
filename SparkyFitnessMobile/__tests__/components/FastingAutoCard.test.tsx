import { fireEvent, render } from '@testing-library/react-native';
import FastingAutoCard from '../../src/components/FastingAutoCard';
import type { FastingPreferences } from '../../src/types/fasting';

const mockMutate = jest.fn();
let mockPreferences: Partial<FastingPreferences> | undefined;
jest.mock('../../src/hooks/useFasting', () => ({
  useFastingPreferences: () => ({ data: mockPreferences }),
  useUpdateFastingPreferences: () => ({ mutate: mockMutate, isPending: false }),
}));

describe('FastingAutoCard', () => {
  const onOpenSettings = jest.fn();
  beforeEach(() => {
    jest.clearAllMocks();
    mockPreferences = { auto_calculate: false, target_fasting_hours: 16 };
  });

  it('turns the automatic fast on at once', () => {
    const view = render(<FastingAutoCard onOpenSettings={onOpenSettings} />);
    fireEvent(view.getByRole('switch'), 'valueChange', true);
    expect(mockMutate.mock.calls[0][0]).toEqual({ auto_calculate: true });
  });

  it.each([
    ['18:6', '18:6 Warrior', 18, 6],
    ['14:10', 'Custom', 14, 10],
  ])('saves %s as the length of a fast', (label, name, fasting, eating) => {
    const view = render(<FastingAutoCard onOpenSettings={onOpenSettings} />);
    fireEvent.press(view.getByText(label));
    expect(mockMutate.mock.calls[0][0]).toEqual({
      default_protocol: name,
      target_fasting_hours: fasting,
      target_eating_hours: eating,
    });
  });

  it('shows a length of its own and opens the settings for it', () => {
    mockPreferences = { auto_calculate: true, target_fasting_hours: 15 };
    const view = render(<FastingAutoCard onOpenSettings={onOpenSettings} />);
    fireEvent.press(view.getByText('15 hours'));
    expect(onOpenSettings).toHaveBeenCalled();
    expect(mockMutate).not.toHaveBeenCalled();
  });

  it('shows nothing until the settings are known', () => {
    mockPreferences = undefined;
    const view = render(<FastingAutoCard onOpenSettings={onOpenSettings} />);
    expect(view.queryByTestId('fasting-auto-card')).toBeNull();
  });
});
