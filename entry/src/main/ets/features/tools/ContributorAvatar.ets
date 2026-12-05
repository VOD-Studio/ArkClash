import { AppearanceState, appAppearance } from '../../components/AppearanceState';
import { ContributorAvatarStore, contributorAvatars } from './ContributorAvatars';
import { contributorInitial } from './ContributorsData';

/** 贡献者头像：有缓存的 GitHub 头像就显示图片，没有就用名字首字母和各自的颜色。 */
@ComponentV2
export struct ContributorAvatar {
  @Local private appStyle: AppearanceState = appAppearance;
  @Local private avatars: ContributorAvatarStore = contributorAvatars;
  @Param name: string = '';
  @Param login: string = '';
  @Param tint: string = '#0A59F7';
  @Param avatarSize: number = 38;

  build() {
    Stack() {
      if (this.avatars.get(this.login) !== undefined) {
        Image(this.avatars.get(this.login))
          .width(this.avatarSize)
          .height(this.avatarSize)
          .borderRadius(this.avatarSize / 2)
      } else {
        Text(contributorInitial(this.name))
          .fontFamily(this.appStyle.fontFamily)
          .fontSize(this.avatarSize * 0.42)
          .fontWeight(600)
          .fontColor('#FFFFFF')
      }
    }
    .width(this.avatarSize)
    .height(this.avatarSize)
    .borderRadius(this.avatarSize / 2)
    .backgroundColor(this.tint)
    .flexShrink(0)
  }
}
