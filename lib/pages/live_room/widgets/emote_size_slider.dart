import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:material_ui/material_ui.dart';

class LiveEmoteSizeSlider extends StatelessWidget {
  const LiveEmoteSizeSlider({
    super.key,
    required this.percent,
    required this.onChanged,
  });

  final int percent;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: .min,
      children: [
        Row(
          children: [
            Expanded(child: Text('飘屏表情大小 $percent%')),
            IconButton(
              tooltip: '恢复默认大小',
              icon: const Icon(Icons.refresh),
              onPressed: () => onChanged(Pref.defaultLiveDanmakuEmoteSize),
            ),
          ],
        ),
        Slider(
          min: Pref.minLiveDanmakuEmoteSize.toDouble(),
          max: Pref.maxLiveDanmakuEmoteSize.toDouble(),
          divisions:
              (Pref.maxLiveDanmakuEmoteSize - Pref.minLiveDanmakuEmoteSize) ~/
              10,
          value: percent.toDouble(),
          label: '$percent%',
          onChanged: (value) => onChanged(value.round()),
        ),
      ],
    );
  }
}
